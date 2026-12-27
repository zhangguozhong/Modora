import Foundation

/// 以泛型绑定模块、请求和页面类型，注册阶段仅保存构建闭包。
@MainActor
public struct ModuleDestination {
    let key: Any.Type
    let owner: ObjectIdentifier
    let render: (any SubApplication, any ModuleRoute, ModuleRouter) throws -> Any

    public init<M: SubApplication, R: ModuleRoute, Output>(
        _ type: R.Type,
        page: @escaping @MainActor (M, R, ModuleRouter) throws -> Output
    ) {
        key = type
        owner = ObjectIdentifier(M.self)
        // 注册时校验 M，派发时按 R 的精确类型查找。
        render = { module, route, router in
            guard let target = module as? M, let request = route as? R else {
                throw ModoraError.invalidDestination(module: M.self, route: R.self)
            }
            return try page(target, request, router)
        }
    }
}
