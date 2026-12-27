/// 注册时完成所有权校验。每次重建目录都生成一张与该窗口禁用列表一致的表，
/// 不复用旧表中的历史目标，也不在查询时创建服务或执行拦截器。
@MainActor
struct RouteCatalog {
    /// 注册描述保留旧拦截器所需的元数据。是否应创建实例只由建表时判定，
    /// 来源则用于卸载挂载到其他子应用的路由组，两种身份不能互相替代。
    struct RouteDescriptor {
        let registration: ModuleDescriptor
        let destination: ModuleDestination
        let source: ObjectIdentifier?
        let requiresInstance: Bool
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

    mutating func add(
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
