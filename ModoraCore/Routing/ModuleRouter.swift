import Foundation

/// 页面范围内的路由入口。容器会丢弃已失效页面发出的请求。
@MainActor
public struct ModuleRouter {
    let navigate: (any ModuleRoute) -> Void
    /// 由业务页面发起跳转。构建页面期间的请求暂存到当前事务，成功后再排队执行。
    /// 页面被替换后，即使异步任务仍持有旧路由器，迟到的请求也不会影响新页面。
    public func open<R: ModuleRoute>(_ route: R) {
        navigate(route)
    }
}
