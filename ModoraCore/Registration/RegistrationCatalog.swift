import Foundation

/// 从可用入口声明建立索引，不初始化模块。重复项会被标记为不可解析，避免链接顺序决定结果。
@MainActor
package struct RegistrationCatalog {
    package private(set) var services = ServiceCatalog()
    package private(set) var routes = RouteDirectory()
    package var issues: [ModoraError] = []

    package init(
        _ items: [ModuleDescriptor],
        capabilities: CapabilityStore,
        byID: [ObjectIdentifier: ModuleDescriptor],
        independent: [ServiceDescriptor],
        disabled: Set<ObjectIdentifier> = []
    ) {
        for descriptor in independent where descriptor.factory.overridesRegistration {
            services.add(descriptor.factory.type, .factory(descriptor), issues: &issues)
        }
        for descriptor in independent where !descriptor.factory.overridesRegistration {
            services.add(descriptor.factory.type, .factory(descriptor), issues: &issues)
        }
        for item in items {
            if item.routeSource == nil {
                guard capabilities.module != nil, capabilities.presentation != nil else {
                    issues.append(.discoveryFailed("模块声明缺少执行能力：\(item.name)"))
                    continue
                }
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
            }
            // 只读取一次业务声明。路由专用的类型和索引都由目的地所属包提供。
            var destinations: [ModuleDestination] = []
            if let app = item.subApplicationType {
                destinations = app.destinations + app.modoraRoutes
                destinations.first?.install(capabilities)
            }
            if item.routeSource != nil || !destinations.isEmpty {
                if routes.index == nil {
                    routes.index = capabilities.makeIndex?()
                }
                guard let index = routes.index, capabilities.routing != nil,
                    capabilities.presentation != nil
                else {
                    issues.append(.discoveryFailed("路由入口缺少执行能力：\(item.name)"))
                    continue
                }
                index.register(
                    item,
                    destinations: destinations,
                    byID: byID,
                    disabled: disabled,
                    issues: &issues
                )
            }
        }
    }
}
