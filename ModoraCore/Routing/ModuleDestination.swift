import Foundation

/// 以泛型绑定模块、请求和页面类型，注册阶段仅保存构建闭包。
@MainActor
public struct ModuleDestination {
    let key: Any.Type
    // 入口种类只由请求类型决定，在建表时判定一次，避免每次查询或打开都做协议转换。
    let isAction: Bool
    /// 宏生成的 Action 已由编译器约束为 Void。手写闭包仍需在执行副作用前检查。
    let outputType: Any.Type
    let actionServices: [Any.Type]
    let owner: ObjectIdentifier
    // 旧 destinations 只取路由器，按需生成上下文，避免为未使用注入的页面分配服务作用域。
    let render:
        ((any ApplicationModule)?, any ModuleRoute, ModuleRouter, () -> RouteContext) throws -> Any

    /// 只有参数列表中没有上下文的路由才会由宏选用此入口。返回类型和依赖仍在注册时检查，
    /// 带有 requiredServices 的操作即使不接收上下文，也必须走普通准备流程。
    private(set) var directAction: ((any ModuleRoute) throws -> Any)?
    public init<R: ModuleRoute, Output>(
        contextFree type: R.Type,
        owner: any ApplicationModule.Type,
        build: @escaping @MainActor (R) throws -> Output
    ) {
        key = type
        self.owner = ObjectIdentifier(owner)
        outputType = Output.self
        let action = type as? any ActionRoute.Type
        isAction = action != nil
        actionServices = action?.requiredServices ?? []
        let invoke: (any ModuleRoute) throws -> Any = { request in
            guard let route = request as? R else {
                throw ModoraError.invalidDestination(module: owner, route: R.self)
            }
            return try build(route)
        }
        render = { _, request, _, _ in
            try invoke(request)
        }
        if isAction && actionServices.isEmpty && Output.self == Void.self {
            directAction = invoke
        }
    }

    /// 路由方法宏的底层入口。owner 由索引归属决定，页面无需知道具体模块名称。
    public init<R: ModuleRoute, Output>(
        _ type: R.Type,
        owner: any ApplicationModule.Type,
        dependencies: [Any.Type] = [],
        build: @escaping @MainActor (R, RouteContext) throws -> Output
    ) {
        key = type
        outputType = Output.self
        let action = type as? any ActionRoute.Type
        isAction = action != nil
        actionServices =
            action.map {
                $0.requiredServices + dependencies
            } ?? []
        self.owner = ObjectIdentifier(owner)
        render = { _, request, _, context in
            guard let route = request as? R else {
                throw ModoraError.invalidDestination(module: owner, route: R.self)
            }
            return try build(route, context())
        }
    }

    public init<M: SubApplication, R: ModuleRoute, Output>(
        _ type: R.Type,
        page: @escaping @MainActor (M, R, ModuleRouter) throws -> Output
    ) {
        key = type
        outputType = Output.self
        let action = type as? any ActionRoute.Type
        isAction = action != nil
        actionServices = action?.requiredServices ?? []
        owner = ObjectIdentifier(M.self)
        // 注册时校验 M，派发时按 R 的精确类型查找。
        render = { module, route, router, _ in
            guard let target = module as? M, let request = route as? R else {
                throw ModoraError.invalidDestination(module: M.self, route: R.self)
            }
            return try page(target, request, router)
        }
    }
}
