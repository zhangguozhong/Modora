import ModoraCore
import ModoraPresentation

/// 注册时完成所有权校验。每次重建目录都生成一张与该窗口禁用列表一致的表，
/// 不复用旧表中的历史目标，也不在查询时创建服务或执行拦截器。
@MainActor
final class RouteCatalog: RouteIndex {
    func register(
        _ item: ModuleDescriptor,
        destinations: [ModuleDestination],
        byID: [ObjectIdentifier: ModuleDescriptor],
        disabled: Set<ObjectIdentifier>,
        issues: inout [ModoraError]
    ) {
        func registerDestinations(
            _ destinations: [ModuleDestination],
            to item: ModuleDescriptor,
            source: ObjectIdentifier? = nil
        ) {
            add(destinations, to: item, source: source, issues: &issues)
        }
        if item.isSubApp {
            registerDestinations(destinations, to: item)
        } else if let provider = item.routeProvider {
            // 绑定的路由复用所属子应用实例。禁用子应用时绝不能退化为独立路由。
            let target: ModuleDescriptor
            if let declared = provider.modoraOwner {
                guard let owner = declared as? any ApplicationEntry.Type else {
                    issues.append(.discoveryFailed("路由所有者必须是子应用：\(provider)"))
                    return
                }
                guard let entry = byID[ObjectIdentifier(owner)], !disabled.contains(entry.id)
                else {
                    if !disabled.contains(ObjectIdentifier(owner)) {
                        issues.append(.moduleNotFound(owner))
                    }
                    return
                }
                target = entry
            } else {
                target = item
            }
            registerDestinations(
                provider.modoraDestinations(for: target.type),
                to: target,
                source: item.id
            )
        }
    }

    private var routes: [ObjectIdentifier: RouteDescriptor] = [:]
    private var invalidRoutes = Set<ObjectIdentifier>()
    func source(for key: ObjectIdentifier) -> ObjectIdentifier? {
        routes[key]?.source
    }

    func canOpen(_ key: ObjectIdentifier) -> Bool {
        !invalidRoutes.contains(key) && routes[key]?.destination.isAction == false
    }

    /// 使用具体错误类型兼容较老编译器，调用方分别决定发布错误或向外抛出。
    func lookup(_ type: Any.Type) -> Result<RouteDescriptor, ModoraError> {
        let key = ObjectIdentifier(type)
        if invalidRoutes.contains(key) {
            return .failure(.duplicateRoute(type))
        }
        guard let entry = routes[key] else {
            return .failure(.routeNotFound(type))
        }
        return .success(entry)
    }

    private func add(
        _ destinations: [ModuleDestination],
        to item: ModuleDescriptor,
        source: ObjectIdentifier?,
        issues: inout [ModoraError]
    ) {
        for destination in destinations {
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
                routes[key] = RouteDescriptor(
                    registration: item,
                    destination: destination,
                    source: source == item.id ? nil : source,
                    requiresInstance: item.routeProvider == nil
                )
            }
        }
    }
}
