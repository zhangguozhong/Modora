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
        let page = ResourceScope(external: T.self)
        let lease = ScopeLease(id: UUID())
        page.lease = lease
        return try await serviceRequest(T.self, page: page) { context in
            context.lease = lease
            try context.bind(value)
            if Swift.type(of: value) is AnyClass {
                page.transferRoot(value as AnyObject, deferred: context.hasDeferredBinding)
            }
            return ScopedValue(value: value, lease: lease)
        }
    }

    /// 只在窗口队列消费时读取已提交的独立缓存。目录更新、重置和断开都按队列顺序生效。
    /// 模块提供者还需要记录使用关系，页面服务需要租约，二者继续走完整解析路径。
    private func cachedService<T>(_ type: Any.Type, as result: T.Type) throws -> T? {
        let key = ObjectIdentifier(type)
        guard !catalog.services.conflicts.contains(key),
            case .factory(let entry) = catalog.services.entries[key], entry.module == nil
        else {
            return nil
        }
        switch try entry.factory.definition().scope {
        case .session: return serviceContainer.session[key] as? T
        case .scene: return serviceContainer.scene[key] as? T
        case .application:
            guard let shared = serviceContainer.application[key]?.entry, shared.committed else {
                return nil
            }
            try shared.dependencies.validate(catalog.services, service: type)
            return shared.value as? T
        case .module, .page, .transient: return nil
        }
    }

    private func serviceRequest<T>(
        _ type: Any.Type,
        page: ResourceScope?,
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
        let cancellation = OperationCancellation()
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
                                    if cancellation.isCancelled {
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
