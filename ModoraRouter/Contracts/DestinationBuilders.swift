import ModoraCore

/// 所有构造器都绑定同一装配入口。无上下文操作保留同步快速路径。
extension ModuleDestination {
    public init<R: ModuleRoute, Output>(
        contextFree type: R.Type,
        owner: any ApplicationModule.Type,
        build: @escaping @MainActor (R) throws -> Output
    ) {
        let action = type as? any ActionRoute.Type
        let invoke: (any ModuleRoute) throws -> Any = { request in
            guard let route = request as? R else {
                throw ModoraError.invalidDestination(module: owner, route: R.self)
            }
            return try build(route)
        }
        self.init(
            key: type,
            owner: owner,
            output: Output.self,
            services: action?.requiredServices,
            install: RouterInstaller.install,
            direct: invoke
        ) { _, request, _, _ in
            try invoke(request)
        }
    }

    /// 路由方法宏的底层入口。owner 由索引归属决定，页面无需知道具体模块名称。
    public init<R: ModuleRoute, Output>(
        _ type: R.Type,
        owner: any ApplicationModule.Type,
        dependencies: [Any.Type] = [],
        build: @escaping @MainActor (R, RouteContext) throws -> Output
    ) {
        let action = type as? any ActionRoute.Type
        self.init(
            key: type,
            owner: owner,
            output: Output.self,
            services: action.map {
                $0.requiredServices + dependencies
            },
            install: RouterInstaller.install
        ) { module, request, router, context in
            guard let route = request as? R else {
                throw ModoraError.invalidDestination(module: owner, route: R.self)
            }
            return try build(
                route,
                RouteContext(router: router, services: context(), module: module)
            )
        }
    }

    public init<M: ApplicationEntry, R: ModuleRoute, Output>(
        _ type: R.Type,
        page: @escaping @MainActor (M, R, ModuleRouter) throws -> Output
    ) {
        let action = type as? any ActionRoute.Type
        // 注册时校验 M，派发时按 R 的精确类型查找。
        self.init(
            key: type,
            owner: M.self,
            output: Output.self,
            services: action?.requiredServices,
            install: RouterInstaller.install
        ) { module, route, router, _ in
            guard let target = module as? M, let request = route as? R else {
                throw ModoraError.invalidDestination(module: M.self, route: R.self)
            }
            return try page(target, request, router)
        }
    }
}
