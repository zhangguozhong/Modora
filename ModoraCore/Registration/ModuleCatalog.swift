import Foundation

/// 从可用入口声明建立索引，不初始化模块。重复项会被标记为不可解析，避免链接顺序决定结果。
@MainActor
struct ModuleCatalog {
    enum Provider {
        case module(ModuleDescriptor)
        case factory(ModuleDescriptor, ServiceFactory)
    }
    var services: [ObjectIdentifier: Provider] = [:]
    var routes: [ObjectIdentifier: (ModuleDescriptor, ModuleDestination)] = [:]
    var invalidServices = Set<ObjectIdentifier>()
    var invalidRoutes = Set<ObjectIdentifier>()
    var issues: [ModoraError] = []

    init(_ items: [ModuleDescriptor]) {
        for item in items {
            for type in item.type.provides {
                add(type, .module(item))
            }
            for factory in item.type.factories {
                add(factory.type, .factory(item, factory))
            }
            guard let app = item.subApplicationType else {
                continue
            }
            for destination in app.destinations {
                let key = ObjectIdentifier(destination.key)
                // 检查目标闭包声明的模块类型，避免路由被挂载到其他模块。
                guard destination.owner == item.id else {
                    issues.append(.invalidDestination(module: item.type, route: destination.key))
                    continue
                }
                if routes[key] != nil {
                    invalidRoutes.insert(key)
                    issues.append(.duplicateRoute(destination.key))
                } else {
                    routes[key] = (item, destination)
                }
            }
        }
    }

    private mutating func add(_ type: Any.Type, _ provider: Provider) {
        let key = ObjectIdentifier(type)
        if services[key] != nil {
            invalidServices.insert(key)
            issues.append(.duplicateService(type))
        } else {
            services[key] = provider
        }
    }
}
