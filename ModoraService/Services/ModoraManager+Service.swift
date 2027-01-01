import ModoraCore
import Foundation

extension ModoraManager {
    /// 从当前窗口直接获取服务，无需页面、路由或子应用。模块和页面作用域必须通过对应的注入上下文解析。
    /// 直接获取的模块实例按显式启动处理，直至卸载或相应生命周期结束。
    public func service<T>(_ type: T.Type) async throws -> T {
        if pendingUI?.waiting == true,
            case .factory(let d) = catalog.services.entries[ObjectIdentifier(type)], d.module == nil
        {
            return try independentService(type)
        }
        return try await serviceRequest(type, page: nil, standalone: type) { context in
            try context.resolve(type)
        }
    }

    private func independentService<T>(_ type: T.Type) throws -> T {
        // 仅放行无需模块 prepare 的独立同步工厂。不要跨挂起点借用导航事务。
        if let p = pendingUI, p.waiting, let t = p.owner, currentOperation === t, acceptsInput,
            !isDisconnected, t.generation == contextGeneration, !t.isCancelled,
            case .factory(let d) = catalog.services.entries[ObjectIdentifier(type)], d.module == nil
        {
            try Task.checkCancellation()
            let before = serviceContainer
            let delta = t.serviceParticipant as? FactoryChanges
            // readyService 的缓存命中路径不进入工厂，必须在借出缓存前拒绝同键候选值。
            let key = ObjectIdentifier(type)
            if let prior = delta?.original,
                (before.scene[key] != nil && prior.scene[key] == nil
                    || before.session[key] != nil && prior.session[key] == nil
                    || before.application[key] != nil && prior.application[key] == nil)
            {
                throw ModoraError.serviceInitializing(type)
            }
            return try scheduler.separate {
                currentOperation = nil
                defer { currentOperation = t }
                guard
                    let value = try resolveOnDemand(
                        type,
                        optional: false,
                        authorization: {
                            guard self.pendingUI === p, p.owner === t, p.waiting,
                                self.contextGeneration == t.generation && !t.isCancelled
                            else { throw CancellationError() }
                        }
                    )
                else { throw ModoraError.injectionEnded }
                // 把独立成功写入合并到候选事务的回滚基线。不会发布候选值。
                if let delta {
                    for (k, v) in serviceContainer.session where before.session[k] == nil {
                        delta.original.session[k] = v
                    }
                    for (k, v) in serviceContainer.scene where before.scene[k] == nil {
                        delta.original.scene[k] = v
                    }
                    for (k, v) in serviceContainer.application where before.application[k] == nil {
                        delta.original.application[k] = v
                    }
                }
                return value
            }
        }
        throw ModoraError.injectionEnded
    }

    /// 为宿主构造的 View、VC 或 ViewModel 显式指定窗口。返回值及已绑定的包装器共享租约。
    /// 释放最后一个引用时结束作用域，重置、断开或级联卸载时立即使旧绑定失效。
    public func bind<T: ServiceInjectable>(_ value: T) async throws -> ScopedValue<T> {
        try await construct { _ in value }
    }

    /// 在当前管理器的事务中创建一个新对象。包装器从同步构造环境取得所属事务，
    /// 所有异步准备完成才对外发布。请勿在 init 中读取依赖或提前泄露构造结果。
    /// 闭包应就地构造对象。作用域只管理本次构造的包装器，不检查返回值的成员。
    /// 外部预建实例需要补绑时，应显式实现 ServiceInjectable 并使用 bind。
    public func make<T>(_ build: @escaping @MainActor () throws -> T) async throws -> ScopedValue<T>
    {
        try await construct { context in
            try context.checkedBuild(build)
        }
    }

    /// 预建实例和现场创建的根对象使用同一条交付路径。同步钩子可以组合刚解析的字段，
    /// 但返回后必须立即封闭租约。异步准备期间，即便调用方仍持有预建实例也不能提前读。
    private func construct<T>(
        _ build: @escaping @MainActor (InjectionContext) throws -> T
    ) async throws -> ScopedValue<T> {
        let page = ResourceScope(external: T.self)
        let lease = ScopeLease(id: UUID())
        page.lease = lease
        let result = try await serviceRequest(T.self, page: page) { context in
            context.lease = lease
            let value = try build(context)
            try context.finishConstruction(value)
            lease.protectDelivery(in: self)
            if Swift.type(of: value as Any) is AnyClass {
                page.transferRoot(value as AnyObject, deferred: context.hasDeferredBinding)
            }
            return ScopedValue(value: value, lease: lease)
        }
        try Task.checkCancellation()
        guard result.isValid else { throw ModoraError.injectionEnded }
        return result
    }

    /// 只在窗口队列消费时读取已提交的独立缓存。目录更新、重置和断开都按队列顺序生效。
    /// 模块提供者还需要记录使用关系，页面服务需要租约，二者继续走完整解析路径。
    func cachedService<T>(
        _ type: Any.Type,
        as result: T.Type,
        committed: ServiceContainer? = nil
    ) throws -> T? {
        let key = ObjectIdentifier(type)
        guard !catalog.services.conflicts.contains(key),
            case .factory(let entry) = catalog.services.entries[key], entry.module == nil
        else {
            return nil
        }
        let cache = committed ?? serviceContainer
        // resetSession 先切换代次，稍后才清理旧对象。同步读取与事务初始快照都必须
        // 经过这里，避免刚构造的新模型读到上一个账号或旧窗口的实例。
        switch try entry.factory.definition().scope {
        case .session:
            guard cache.generation == contextGeneration else { return nil }
            return cache.session[key] as? T
        case .scene:
            guard cache.generation == contextGeneration else { return nil }
            return cache.scene[key] as? T
        case .application:
            guard let shared = cache.application[key]?.entry, shared.committed else {
                return nil
            }
            try shared.dependencies.validate(catalog.services, service: type)
            return shared.value as? T
        case .module, .page, .transient: return nil
        }
    }

    /// 同步路径不调用工厂、不启动模块，不读取其它事务中的暂存实例。
    func readyService<T>(_ type: T.Type, optional: Bool) throws -> T? {
        let key = ObjectIdentifier(type)
        guard !catalog.services.conflicts.contains(key) else {
            throw ModoraError.duplicateService(type)
        }
        guard catalog.services.entries[key] != nil else {
            if optional { return nil }
            throw ModoraError.missingService(module: ModoraManager.self, service: type)
        }
        // 异步 prepare 暂停期间只允许看到事务开始前的已提交快照。
        let snapshot = (currentOperation?.serviceParticipant as? FactoryChanges)?.original
        guard let result = try cachedService(type, as: type, committed: snapshot) else {
            throw InjectionError.notReady(type)
        }
        return result
    }

    func serviceRequest<T>(
        _ type: Any.Type,
        page: ResourceScope?,
        demand: LazyDemand? = nil,
        standalone: T.Type? = nil,
        authorization: (@MainActor () throws -> Void)? = nil,
        build: @escaping @MainActor (InjectionContext) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        guard acceptsInput else {
            throw ModoraError.injectionEnded
        }
        let endWait = try ServiceResolution.beginWait(for: self, type: type)
        defer {
            endWait?()
        }
        let epoch = contextGeneration
        let sourceOrigin = OperationOrigin.current
        let caller = EventExecution.current
        let cancellation = demand?.cancellation ?? OperationCancellation()
        let unsubscribe = cancellation.observeQueue(in: self)
        defer {
            unsubscribe?()
        }
        return try await withTaskCancellationHandler(
            operation: {
                try await withMainActorResult { continuation in
                    cancellation.onQueuedCancel = { error in
                        continuation.resume(throwing: error)
                    }
                    var independent: (@MainActor () -> Void)?
                    if let standalone,
                        case .factory(let d) = catalog.services.entries[
                            ObjectIdentifier(standalone)
                        ], d.module == nil
                    {
                        independent = { [self] in
                            guard cancellation.begin() else { return }
                            do {
                                guard !cancellation.isCancelled, epoch == self.contextGeneration,
                                    sourceOrigin?.revoked != true, caller?.valid != false
                                else { throw CancellationError() }
                                let value = try self.independentService(standalone)
                                continuation.resume(returning: MainActorResult(value))
                            } catch { continuation.resume(throwing: error) }
                        }
                    }
                    scheduler.submit(
                        .resolveService { [self] in
                            guard cancellation.begin() else {
                                return
                            }
                            do {
                                let validate = {
                                    try authorization?()
                                    if cancellation.isCancelled || demand?.active == false {
                                        throw CancellationError()
                                    }
                                    guard epoch == self.contextGeneration, !self.isDisconnected,
                                        sourceOrigin?.revoked != true, caller?.valid != false
                                    else {
                                        throw ModoraError.injectionEnded
                                    }
                                }
                                try validate()
                                if page == nil, let cached = try cachedService(type, as: T.self) {
                                    try validate()
                                    continuation.resume(returning: MainActorResult(cached))
                                    return
                                }
                                let result = try await self.buildService(
                                    type,
                                    page: page,
                                    cancellation: cancellation,
                                    sourceOrigin: sourceOrigin,
                                    validate: validate,
                                    build: build
                                )
                                continuation.resume(returning: MainActorResult(result))
                            } catch {
                                self.scheduler.recordFailure(error)
                                continuation.resume(throwing: error)
                            }
                        },
                        to: self,
                        cancellation: cancellation,
                        independent: independent
                    )
                }
            },
            onCancel: {
                cancellation.cancel()
            }
        )
    }

    /// 仅缓存未命中或需要建立外部绑定时创建事务。队列只负责调用者的等待和取消，
    /// 服务构造、准备、补偿以及租约提交都在同一窗口的事务上下文中执行。
    private func buildService<T>(
        _ type: Any.Type,
        page: ResourceScope?,
        cancellation: OperationCancellation,
        sourceOrigin: OperationOrigin?,
        validate: @escaping () throws -> Void,
        build: @escaping @MainActor (InjectionContext) throws -> T
    ) async throws -> T {
        let transaction = OperationTransaction(
            root: ObjectIdentifier(type),
            intent: .start,
            manager: self
        )
        beginTransaction(
            transaction,
            category: .service,
            operation: page == nil ? .service : .bind,
            source: sourceOrigin
        )
        transaction.permitted = {
            (try? validate()) != nil
        }
        cancellation.attach(transaction)
        defer {
            finishTransaction(transaction)
        }
        return try await OperationOrigin.$current.withValue(transaction.origin) {
            do {
                try transaction.checkBudget()
                transaction.candidatePage = page
                let context = ServiceResolver.makeContext(
                    in: self,
                    for: nil,
                    transaction: transaction,
                    page: page
                )
                let value: T
                do {
                    defer {
                        page?.cleanup = context.cleanup
                        page?.providers = context.dependencies
                        context.close()
                    }
                    value = try build(context)
                }
                try await transaction.prepare(in: self)
                try validate()
                try transaction.validate(in: self)
                try transaction.checkBudget()
                transaction.commit(in: self)
                if let page, let lease = page.lease {
                    resourceScopes.insert(page, id: lease.id)
                    lease.commit(to: releaseCoordinator)
                    transaction.candidatePage = nil
                } else {
                    for id in context.dependencies
                    where instances[id] != nil {
                        storage.pinned.insert(id)
                    }
                }
                return value
            } catch {
                transaction.rollback(in: self, error: error)
                throw error
            }
        }
    }
}
