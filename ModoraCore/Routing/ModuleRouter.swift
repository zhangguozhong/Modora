import Foundation

/// 页面范围内的路由入口。容器会丢弃已失效页面发出的请求。
@MainActor
public struct ModuleRouter {
    let navigate: (any ModuleRoute) -> Void
    public func open<R: ModuleRoute>(_ route: R) {
        navigate(route)
    }
}
