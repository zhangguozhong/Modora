import ModoraCore
import Foundation

extension ModoraManager {
    /// 从当前窗口直接获取服务，无需页面、路由或子应用。模块和页面作用域必须通过对应的注入上下文解析。
    /// 直接获取的模块实例按显式启动处理，直至卸载或相应生命周期结束。
    public func service<T>(_ type: T.Type) async throws -> T {
        try await serviceRequest(type, page: nil) { context in
            try context.resolve(type)
        }
    }

    /// 为宿主构造的 View、VC 或 ViewModel 显式指定窗口。返回值及已绑定的包装器共享租约。
    /// 释放最后一个引用时结束作用域，重置、断开或级联卸载时立即使旧绑定失效。
    public func bind<T: ServiceInjectable>(_ value: T) async throws -> ScopedValue<T> {
        try await construct { context in
            // 外部对象与内部 make 交付的根必须经过同一所有权检查。
            try context.finishConstruction(value)
            return value
        }
    }

    /// 在当前管理器的事务中创建一个新对象。包装器从同步构造环境取得所属事务，
    /// 所有异步准备完成才对外发布。请勿在 init 中读取依赖或提前泄露构造结果。
    public func make<T>(_ build: @escaping @MainActor () throws -> T) async throws -> ScopedValue<T>
    {
        let result = try await construct { context in
            let value = try context.checkedBuild(build)
            try context.finishConstruction(value)
            // 旧协议可在同步 modoraInject 内组合已解析的字段。退出同步绑定后，
            // 与无宏对象一样，外部读取必须等待异步 prepare 成功并提交租约。
            if let manager = context.manager {
                context.lease?.protectDelivery(in: manager)
            }
            return value
        }
        try Task.checkCancellation()
        guard result.isValid else { throw ModoraError.injectionEnded }
        return result
    }

    private func construct<T>(
        _ build: @escaping @MainActor (InjectionContext) throws -> T
    ) async throws -> ScopedValue<T> {
        let page = ResourceScope(external: T.self)
        let lease = ScopeLease(id: UUID())
        page.lease = lease
        return try await serviceRequest(T.self, page: page) { context in
            context.lease = lease
            let value = try build(context)
            if Swift.type(of: value as Any) is AnyClass {
                page.transferRoot(value as AnyObject, deferred: context.hasDeferredBinding)
            }
            return ScopedValue(value: value, lease: lease)
        }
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
                        cancellation: cancellation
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
