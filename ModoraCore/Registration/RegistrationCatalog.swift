import Foundation

/// 从可用入口声明建立索引，不初始化模块。重复项会被标记为不可解析，避免链接顺序决定结果。
@MainActor
struct RegistrationCatalog {
    private(set) var services = ServiceCatalog()
    private(set) var routes = RouteCatalog()
    var issues: [ModoraError] = []

    init(
        _ items: [ModuleDescriptor],
        byID: [ObjectIdentifier: ModuleDescriptor],
        independent: [ServiceDescriptor],
        disabled: Set<ObjectIdentifier> = []
    ) {
        for descriptor in independent {
            services.add(descriptor.factory.type, .factory(descriptor), issues: &issues)
        }
        for item in items {
            for type in item.type.provides {
                services.add(type, .module(item), issues: &issues)
            }
            for factory in item.type.factories {
                services.add(
                    factory.type,
                    .factory(ServiceDescriptor(id: item.id, module: item, factory: factory)),
                    issues: &issues
                )
            }
            if let app = item.subApplicationType {
                add(app.destinations, to: item)
                add(app.modoraRoutes, to: item)
            } else if let provider = item.routeProvider {
                // 绑定的路由复用所属子应用实例。禁用子应用时绝不能退化为独立路由。
                let target: ModuleDescriptor
                if let owner = provider.modoraOwner {
                    guard let entry = byID[ObjectIdentifier(owner)], !disabled.contains(entry.id)
                    else {
                        if !disabled.contains(ObjectIdentifier(owner)) {
                            issues.append(.moduleNotFound(owner))
                        }
                        continue
                    }
                    target = entry
                } else {
                    target = item
                }
                add(provider.modoraDestinations(for: target.type), to: target, source: item.id)
            }
        }
    }

    private mutating func add(
        _ destinations: [ModuleDestination],
        to item: ModuleDescriptor,
        source: ObjectIdentifier? = nil
    ) {
        routes.add(destinations, to: item, source: source, issues: &issues)
    }

}
