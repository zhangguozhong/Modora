import ModoraCore
import ModoraPresentation
import Foundation

extension ModuleRouter {
    /// 由业务页面发起跳转。构建页面期间的请求暂存到当前事务，成功后再排队执行。
    /// 页面被替换后，即使异步任务仍持有旧路由器，迟到的请求也不会影响新页面。
    public func open<R: ModuleRoute>(_ route: R) {
        guard let manager, manager.contextGeneration == generation else {
            return
        }
        // 普通页面在构建期允许暂存重定向。独立组件只在 resolve 成功后才允许主动跳转。
        if manager.currentOperation?.renderingToken == token {
            manager.currentOperation?.pendingRedirects.append(route)
        } else if manager.acceptsRouter(token, generation: generation) {
            manager.enqueue(.route(route, self))
        }
    }
}

public extension ModuleRouter {
    /// 路由器属于获得它的页面或独立组件，旧路由器不能在其他页面或登录会话中复用。
    func canOpen(_ route: any ModuleRoute) -> Bool {
        guard let manager, manager.acceptsRouter(token, generation: generation) else {
            return false
        }
        return manager.canOpen(route)
    }

    func resolve<R: TypedRoute>(_ route: R) async throws -> R.Output {
        try await resolve(route, as: R.Output.self)
    }

    func resolve<T>(_ route: any ModuleRoute, as type: T.Type) async throws -> T {
        guard let manager else {
            throw ModoraError.injectionEnded
        }
        return try await RouteCoordinator(manager: manager).requestResult(
            route,
            as: type,
            source: self,
            operation: .resolve
        )
    }

    func perform<R: ActionRoute>(_ route: R) async throws {
        guard let manager else {
            throw ModoraError.injectionEnded
        }
        try await RouteCoordinator(manager: manager).requestResult(
            route,
            as: Void.self,
            source: self,
            operation: .perform
        )
    }
}

public extension ModoraManager {
    /// 为当前窗口选择可匿名展示的安全入口。正常关闭根页面、主动返回被拒绝均不会触发。
    /// 回退仍须通过现有权限检查，审核不能挂起或重定向。返回 nil 时停留在安全占位。
    /// 仅选择目标，不在闭包内发起导航。闭包由管理器持有，请避免强引用环。
    func setNavigationFallback(_ provider: ((NavigationFallbackContext) -> (any ModuleRoute)?)?) {
        guard acceptsInput else { return }
        fallbackProvider = provider
    }
}
