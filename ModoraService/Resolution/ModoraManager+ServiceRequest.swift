import ModoraCore
import Foundation

extension ModoraManager {
    /// 所有需要排队的解析共用此入口。独立请求可以在导航挂起时读取已提交值，
    /// 页面来源和延迟注入仍需在消费时复核授权、代次及事务归属。
    func serviceRequest<T>(
        _ type: Any.Type,
        page: ResourceScope?,
        demand: LazyServiceDemand? = nil,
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
