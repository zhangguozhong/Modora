@_exported import ModoraPresentation
@_exported import ModoraCore

/// 使用 enum + static func 或原有 struct 方法声明一组独立路由，或通过参数将整组路由挂到已有子应用。
@attached(peer, names: prefixed(__modoraEntry_))
@attached(member, names: named(modoraOwner))
@attached(memberAttribute)
@attached(extension, conformances: RouteProviding, names: named(modoraDestinations))
public macro RouteProvider(_ owner: (any ApplicationEntry.Type)? = nil) =
    #externalMacro(module: "ModoraMacros", type: "RouteProviderMacro")

/// 标识同步页面构建方法。方法可以抛错，首个参数为具体请求，后续可接收 RouteContext 或 ModuleRouter。
@attached(peer)
public macro Route() = #externalMacro(module: "ModoraMacros", type: "RouteMacro")

extension ModoraManager: RoutingOperations {
    /// 通过路由提供者本身获取管理描述，不要求宿主识别内部适配类型。
    public func descriptor<P: RouteProviding>(for provider: P.Type) -> ModuleDescriptor? {
        modulesByID[ObjectIdentifier(modoraRouteType(provider))]
    }
    /// 按路由请求的实际类型查找唯一目标，不需要模块名或 URL 映射表。
    public func open(_ route: any ModuleRoute) {
        if route is any CoalescingRoute { _ = submit(route) } else { enqueue(.route(route)) }
    }

}

extension ModoraManager {
    /// 先验证唯一目的地，再交给统一的激活入口执行权限检查、注入与页面构建。
    package func presentRoute(_ route: any ModuleRoute) async {
        let type = Swift.type(of: route)
        let entry: ModuleDescriptor
        let destination: ModuleDestination
        switch catalog.routes.lookup(type) {
        case .failure(let error):
            reportError(error)
            return
        case .success(let match):
            entry = match.registration
            destination = match.destination
        }
        guard destination.supports(.open) else {
            reportError(.notNavigable(entry.type))
            return
        }
        await activate(
            entry,
            intent: .present(route: route, navigation: .push),
            destination: destination
        )
    }
}

extension ModoraManager {
    /// 路由组不需要创建业务实例，独立查询不触发构建。
    public var routeProviders: [ModuleDescriptor] {
        registeredRouteProviders
    }
}
