/// 注册时完成所有权校验。每次重建目录都生成一张与该窗口禁用列表一致的表，
/// 不复用旧表中的历史目标，也不在查询时创建服务或执行拦截器。
@MainActor
struct RouteTable {
    typealias Entry = (ModuleDescriptor, ModuleDestination)
    private var routes: [ObjectIdentifier: Entry] = [:]
    private var invalidRoutes = Set<ObjectIdentifier>()
    private(set) var sources: [ObjectIdentifier: ObjectIdentifier] = [:]

    func canOpen(_ key: ObjectIdentifier) -> Bool {
        !invalidRoutes.contains(key) && routes[key]?.1.isAction == false
    }

    /// 使用具体错误类型兼容较老编译器，调用方分别决定发布错误或向外抛出。
    func lookup(_ type: Any.Type) -> Result<Entry, ModoraError> {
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
                routes[key] = (item, destination)
                if let source, source != item.id {
                    sources[key] = source
                }
            }
        }
    }

}
