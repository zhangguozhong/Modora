import Foundation

/// 解析器本身不保存服务。同步闭包只在注入上下文关闭前使用，延迟闭包弱持有窗口。
@MainActor
package enum ServiceResolver {
    /// 模块和页面共用同一份索引及构造事务。同步查找结束后立即关闭上下文。
    package static func makeContext(
        in manager: ModoraManager,
        for item: ModuleDescriptor?,
        transaction: OperationTransaction,
        page: ResourceScope?
    ) -> InjectionContext {
        let services = InjectionContext()
        services.manager = manager
        services.contains = { [unowned manager, unowned services] type in
            (type == ModuleRouter.self && services.router != nil)
                || manager.catalog.services.entries[ObjectIdentifier(type)] != nil
        }
        // 延迟注入仅借用所属窗口与资源身份。请求实现由属性包装器直接引用。
        services.bindingOwner = item
        services.bindingScope = page
        services.bindingGeneration = transaction.generation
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
