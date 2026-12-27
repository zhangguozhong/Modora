import Foundation

/// 延迟服务与路由共享调度器，但仅在 prepare 成功后提交依赖，不发布页面。
@MainActor
enum DeferredServiceResolver {
    /// 延迟依赖仍由窗口队列串行处理。与普通命令不同，重置时必须唤醒等待者，
    /// 因此保留命令并校验实例身份，不能让旧页面的请求绑定到新会话的同名模块。
    static func request(
        in manager: ModoraManager,
        _ type: Any.Type,
        owner: ModuleDescriptor,
        page: PageScope?,
        accepts: @escaping (Any) -> Bool
    ) async throws -> Any {
        try Task.checkCancellation()
        guard let instance = manager.instances[owner.id], EventExecution.current?.valid != false
        else {
            throw ModoraError.injectionEnded
        }
        let generation = manager.contextGeneration
        let caller = EventExecution.current
        return try await withCheckedThrowingContinuation { continuation in
            manager.scheduler.submit(
                .resolveService { [weak manager, weak instance] in
                    guard let manager, let instance, caller?.valid != false,
                        manager.contextGeneration == generation,
                        manager.instances[owner.id] === instance,
                        page == nil || manager.pageScope === page
                            || manager.routeScopes.contains(page),
                        !manager.isDisconnected
                    else {
                        continuation.resume(throwing: ModoraError.injectionEnded)
                        return
                    }
                    do {
                        let service = try await resolveDeferred(
                            in: manager,
                            type,
                            owner: owner,
                            page: page,
                            accepts: accepts
                        )
                        continuation.resume(returning: service)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                },
                to: manager
            )
        }
    }

    /// 只在提供者准备成功后加入依赖图。失败时撤销本次创建的实例和工厂缓存。
    private static func resolveDeferred(
        in manager: ModoraManager,
        _ type: Any.Type,
        owner: ModuleDescriptor,
        page: PageScope?,
        accepts: @escaping (Any) -> Bool
    ) async throws -> Any {
        let transaction = ModuleActivationTransaction(item: owner, intent: .start, manager: manager)
        manager.currentActivation = transaction
        let services = ServiceResolver.makeContext(
            in: manager,
            for: owner,
            transaction: transaction,
            page: page
        )
        defer {
            services.close()
            manager.currentActivation = nil
        }
        do {
            guard let lookup = services.lookup else {
                throw ModoraError.injectionEnded
            }
            let value = try lookup(type)
            // 先验证声明的服务契约再提交，错误的 provides 不应把无效实例留在窗口中。
            guard accepts(value) else {
                throw ModoraError.invalidService(type)
            }
            try await transaction.prepare(in: manager)
            try transaction.validate(in: manager)
            manager.dependencies.commitDeferred(services, owner: owner, page: page)
            manager.applicationContext.serviceStore.commit(
                manager.serviceContainer.application.values
            )
            return value
        } catch {
            transaction.rollback(in: manager)
            throw error
        }
    }
}
