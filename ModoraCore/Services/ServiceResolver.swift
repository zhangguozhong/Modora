import Foundation

/// 解析器本身不保存服务。同步闭包只在注入上下文关闭前使用，延迟闭包弱持有窗口。
@MainActor
enum ServiceResolver {
    /// 模块和页面共用同一份索引及构造事务。同步查找结束后立即关闭上下文。
    static func makeContext(
        in manager: ModoraManager,
        for item: ModuleDescriptor,
        transaction: ModuleActivationTransaction,
        page: PageScope?
    ) -> InjectionContext {
        let services = InjectionContext()
        services.contains = { [unowned manager] type in
            manager.moduleCatalog.services[ObjectIdentifier(type)] != nil
        }
        let isPage = page != nil
        // 页面在绑定时就固定代次，不能等到第一次 get 才读取窗口状态。
        // application 模块可以跨登录存活，其有效性由模块实例及自己的清理动作判定。
        let epoch = transaction.generation
        services.deferred = { [weak manager, weak page] type, accepts in
            guard let manager, !isPage || (page != nil && manager.contextGeneration == epoch) else {
                throw ModoraError.injectionEnded
            }
            return try await DeferredServiceResolver.request(
                in: manager,
                type,
                owner: item,
                page: page,
                accepts: accepts
            )
        }
        services.lookup = { [unowned manager, unowned services] type in
            let key = ObjectIdentifier(type)
            guard !manager.moduleCatalog.invalidServices.contains(key) else {
                throw ModoraError.duplicateService(type)
            }
            guard let source = manager.moduleCatalog.services[key] else {
                throw ModoraError.missingService(module: item.type, service: type)
            }
            if services.executingAction {
                if let prepared = services.preparedValues?.removeValue(forKey: key) {
                    return prepared
                }
                if case .module(let provider) = source, manager.instances[provider.id] == nil {
                    throw ModoraError.serviceInitializing(type)
                }
            }
            switch source {
            case .factory(let owner, let factory):
                let value = try manager.serviceContainer.value(
                    factory,
                    for: item,
                    provider: owner,
                    store: manager.applicationContext.serviceStore,
                    page: page
                )
                if services.lease != nil, Swift.type(of: value) is AnyClass {
                    let id = ObjectIdentifier(value as AnyObject)
                    switch factory.scope {
                    case .page: services.cachedChildren.insert(id)
                    case .transient: break
                    case .module, .session, .scene, .application:
                        services.sharedRoots.insert(id)
                        services.cachedChildren.insert(id)
                    }
                }
                if owner.id != item.id {
                    services.dependencies.insert(owner.id)
                    if page != nil, case .module = factory.scope {
                        services.persistentProviders.insert(owner.id)
                    }
                }
                return value
            case .module(let provider):
                guard
                    page != nil || item.type.lifetime != .application
                        || provider.type.lifetime != .session
                else {
                    throw ModoraError.lifetimeMismatch(module: item.type, service: type)
                }
                let value = try manager.buildInitializationPlan(
                    for: provider,
                    transaction: transaction
                )
                if provider.id != item.id {
                    services.dependencies.insert(provider.id)
                }
                manager.appendLog(for: item, message: "注入 \(type) ← \(provider.name)")
                return value
            }
        }
        return services
    }
}
