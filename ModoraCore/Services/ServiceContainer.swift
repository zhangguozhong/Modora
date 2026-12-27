import Foundation

/// 按类型身份分隔缓存。容器在导航开始时保存值副本，失败时可恢复缓存映射。
@MainActor
struct ServiceContainer {
    typealias Key = ObjectIdentifier
    var application: [Key: ServiceLease] = [:]
    var scene: [Key: Any] = [:]
    var session: [Key: Any] = [:]
    var modules: [Key: [Key: Any]] = [:]

    /// 仅在构造成功后缓存。模块级服务按消费者隔离，瞬时服务每次重新创建。
    mutating func value(
        _ factory: ServiceFactory,
        for owner: ModuleDescriptor,
        provider: ModuleDescriptor,
        store: ApplicationServiceStore,
        page: PageScope? = nil
    ) throws -> Any {
        let key = Key(factory.type)
        switch factory.scope {
        case .application:
            if let lease = application[key] {
                return lease.entry.value
            }
            let entry = try store.acquire(
                ServiceFactoryKey(owner: provider.id, service: key),
                factory: factory
            )
            application[key] = ServiceLease(entry)
            return entry.value
        case .scene:
            if let value = scene[key] {
                return value
            }
            let value = try factory.make()
            scene[key] = value
            return value
        case .session:
            guard page != nil || owner.type.lifetime != .application else {
                throw ModoraError.lifetimeMismatch(module: owner.type, service: factory.type)
            }
            if let value = session[key] {
                return value
            }
            let value = try factory.make()
            session[key] = value
            return value
        case .module:
            if let value = modules[owner.id]?[key] {
                return value
            }
            let value = try factory.make()
            modules[owner.id, default: [:]][key] = value
            return value
        case .page:
            guard let page else {
                throw ModoraError.lifetimeMismatch(module: owner.type, service: factory.type)
            }
            if page.rootKeys.contains(key) {
                guard let root = page.externalRoot else {
                    throw ModoraError.injectionEnded
                }
                return root
            }
            if let value = page.values[key] {
                return value
            }
            let value = try factory.make()
            page.values[key] = value
            return value
        case .transient: return try factory.make()
        }
    }
}
