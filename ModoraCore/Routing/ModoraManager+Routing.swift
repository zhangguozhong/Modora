import Foundation

public extension ModoraManager {
    /// 只查询当前窗口的唯一可导航入口。不构造服务、不执行拦截器，也不保证后续异步准备成功。
    func canOpen(_ route: any ModuleRoute) -> Bool {
        let key = ObjectIdentifier(Swift.type(of: route))
        // 查询只描述窗口和目录，不替调用者授权。提交时仍检查事件和回调的写入许可。
        return canNavigate && catalog.routes.canOpen(key)
    }

    /// 获取强类型结果。整个过程不提交 presentation，不触发子应用进入或退出。
    func resolve<R: TypedRoute>(_ route: R) async throws -> R.Output {
        try await resolve(route, as: R.Output.self)
    }

    /// 旧路由无需改声明也可以显式指定输出类型。类型错误在提交前回滚。
    func resolve<T>(_ route: any ModuleRoute, as type: T.Type) async throws -> T {
        try await RouteCoordinator(manager: self).requestResult(
            route,
            as: type,
            source: nil,
            operation: .resolve
        )
    }

    /// 操作执行后立即结束临时作用域，不保留页面或修改导航历史。
    func perform<R: ActionRoute>(_ route: R) async throws {
        try await RouteCoordinator(manager: self).requestResult(
            route,
            as: Void.self,
            source: nil,
            operation: .perform
        )
    }
}

extension ModoraManager {
    func acceptsRouter(_ token: UUID, generation: UUID) -> Bool {
        contextGeneration == generation && !isDisconnected
            && (presentation?.token == token || routeScopes[token] != nil)
    }

}
