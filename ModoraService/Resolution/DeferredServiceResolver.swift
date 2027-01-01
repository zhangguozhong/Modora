import ModoraCore
import Foundation

/// 延迟服务与路由共享调度器，但仅在 prepare 成功后提交依赖，不发布页面。
@MainActor
enum DeferredServiceResolver {
    /// 延迟依赖仍由窗口队列串行处理。与普通命令不同，重置时必须唤醒等待者，
    /// 因此保留命令并校验实例身份，不能让旧页面的请求绑定到新会话的同名模块。
    static func request(
        in manager: ModoraManager,
        _ type: Any.Type,
        owner: ModuleDescriptor?,
        page: ResourceScope?,
        demand: LazyServiceDemand,
        accepts: @escaping (Any) -> Bool
    ) async throws -> Any {
        try Task.checkCancellation()
        // 独立路由没有模块实例。由页面或外部结果的作用域证明本次绑定仍有效。
        guard demand.activation == nil || demand.activation == manager.activation else {
            throw ModoraError.injectionEnded
        }
        let instance = owner.flatMap {
            manager.instances[$0.id]
        }
        let independent = (owner == nil || owner?.routeSource != nil) && page != nil
        guard (independent || instance != nil), manager.acceptsInput
        else {
            throw ModoraError.injectionEnded
        }
        let generation = manager.contextGeneration
        return try await withMainActorResult { continuation in
            demand.cancellation.onQueuedCancel = { continuation.resume(throwing: $0) }
            manager.scheduler.submit(
                .resolveService { [weak manager, weak instance] in
                    guard demand.cancellation.begin() else { return }
                    guard let manager, demand.active,
                        demand.activation == nil || manager.activation == demand.activation,
                        manager.contextGeneration == generation,
                        independent
                            || (instance != nil
                                && owner.flatMap({
                                    manager.instances[$0.id]
                                }) === instance),
                        page == nil || manager.pageScope === page
                            || manager.resourceScopes.contains(page),
                        !manager.isDisconnected
                    else {
                        manager?.scheduler.recordFailure(ModoraError.injectionEnded)
                        continuation.resume(throwing: ModoraError.injectionEnded)
                        return
                    }
                    do {
                        let service = try await resolveDeferred(
                            in: manager,
                            type,
                            owner: owner,
                            page: page,
                            demand: demand,
                            accepts: accepts
                        )
                        continuation.resume(returning: MainActorResult(service))
                    } catch {
                        manager.scheduler.recordFailure(error)
                        continuation.resume(throwing: error)
                    }
                },
                to: manager,
                cancellation: demand.cancellation
            )
        }
    }

    /// 只在提供者准备成功后加入依赖图。失败时撤销本次创建的实例和工厂缓存。
    private static func resolveDeferred(
        in manager: ModoraManager,
        _ type: Any.Type,
        owner: ModuleDescriptor?,
        page: ResourceScope?,
        demand: LazyServiceDemand,
        accepts: @escaping (Any) -> Bool
    ) async throws -> Any {
        guard let root = owner?.id ?? page?.owner.id else {
            throw ModoraError.injectionEnded
        }
        let transaction = OperationTransaction(root: root, intent: .start, manager: manager)
        demand.transaction = transaction
        transaction.permitted = {
            demand.active
        }
        manager.beginTransaction(transaction, category: .service, operation: .lazy)
        let services = ServiceResolver.makeContext(
            in: manager,
            for: owner,
            transaction: transaction,
            page: page
        )
        defer {
            services.close()
            manager.finishTransaction(transaction)
        }
        return try await OperationOrigin.$current.withValue(transaction.origin) {
            do {
                try transaction.checkBudget()
                guard demand.activation == nil || manager.activation == demand.activation else {
                    throw ModoraError.injectionEnded
                }
                guard let lookup = services.lookup else {
                    throw ModoraError.injectionEnded
                }
                let value = try lookup(type)
                // 先验证声明的服务契约再提交，错误的 provides 不应把无效实例留在窗口中。
                // 包装器在 init 阶段还拿不到所属对象。首次异步读取时根已发布，
                // 必须在提交缓存之前按对象身份核对协议别名，避免根通过延迟属性持有自己。
                // 显式绑定的子对象和页面根可能不同。两个身份都要检查，
                // 否则子对象的缓存可能通过协议别名反向保活整页。
                if let recipient = demand.recipient, value as AnyObject === recipient {
                    throw ModoraError.circularDependency([Swift.type(of: recipient), type])
                }
                let root: AnyObject? =
                    page == nil ? owner.flatMap { manager.instances[$0.id] } : page?.externalRoot
                if let root, value as AnyObject === root {
                    throw ModoraError.circularDependency([Swift.type(of: root), type])
                }
                guard accepts(value) else {
                    throw ModoraError.invalidService(type)
                }
                try await transaction.prepare(in: manager)
                try transaction.validate(in: manager)
                try transaction.checkBudget()
                // prepare 可以挂起，创建回调也可能触发重置。提交前再次核实页面身份和弱租约。
                if let page {
                    guard
                        manager.pageScope === page
                            || (manager.resourceScopes.contains(page) && page.lease != nil)
                    else {
                        throw ModoraError.injectionEnded
                    }
                    for (key, value) in transaction.pageDelta {
                        if let root = page.externalRoot, value as AnyObject === root {
                            page.rootKeys.insert(key)
                        } else {
                            page.values[key] = value
                        }
                    }
                }
                if let owner {
                    manager.dependencies.commitDeferred(services, owner: owner, page: page)
                } else if let page {
                    manager.resourceScopes.add(services.dependencies, to: page)
                }
                transaction.commit(in: manager)
                return value
            } catch {
                transaction.rollback(in: manager, error: error)
                throw error
            }
        }
    }
}
