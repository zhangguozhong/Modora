import Foundation

/// 页面范围内的路由入口。容器会丢弃已失效页面发出的请求。
@MainActor
public struct ModuleRouter {
    // 页面、导航快照和注入属性共享同一个不可变入口。复制路由器时只传递一个引用，
    // 避免重复复制两个 UUID 和创建弱引用存储，窗口本身仍由宿主持有。
    private final class Endpoint {
        weak var manager: ModoraManager?
        let token: UUID
        let generation: UUID

        init(manager: ModoraManager, token: UUID, generation: UUID) {
            self.manager = manager
            self.token = token
            self.generation = generation
        }
    }

    private let endpoint: Endpoint

    init(manager: ModoraManager, token: UUID, generation: UUID) {
        endpoint = Endpoint(manager: manager, token: token, generation: generation)
    }

    private var manager: ModoraManager? {
        endpoint.manager
    }
    var token: UUID {
        endpoint.token
    }
    var generation: UUID {
        endpoint.generation
    }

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
