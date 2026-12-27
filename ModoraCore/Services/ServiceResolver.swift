import Foundation

/// 解析器本身不保存服务。同步闭包只在注入上下文关闭前使用，延迟闭包弱持有窗口。
@MainActor
enum ServiceResolver {
    /// 模块和页面共用同一份索引及构造事务。同步查找结束后立即关闭上下文。
    static func makeContext(
        in manager: ModoraManager,
        for item: ModuleDescriptor?,
        transaction: OperationTransaction,
        page: PageScope?
    ) -> InjectionContext {
        let services = InjectionContext()
        services.manager = manager
        services.contains = { [unowned manager] type in
            manager.catalog.services.entries[ObjectIdentifier(type)] != nil
        }
        let isPage = page != nil
        // 页面在绑定时就固定代次，不能等到第一次 get 才读取窗口状态。
        // application 模块可以跨登录存活，其有效性由模块实例及自己的清理动作判定。
        let epoch = transaction.generation
        services.deferred = { [weak manager, weak page] type, demand, accepts in
            guard let manager, !isPage || (page != nil && manager.contextGeneration == epoch) else {
                throw ModoraError.injectionEnded
            }
            return try await DeferredServiceResolver.request(
                in: manager,
                type,
                owner: item,
                page: page,
                demand: demand,
                accepts: accepts
            )
        }
        services.lookup = { [unowned manager, unowned services] type in
            try ServiceResolutionCoordinator(
                manager: manager,
                owner: item,
                page: page,
                transaction: transaction,
                services: services
            ).resolve(type)
        }
        return services
    }
}
