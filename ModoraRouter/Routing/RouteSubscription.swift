import Foundation
import ModoraCore

/// Core 负责保管和撤销交互，Router 在请求成功结算、等待者恢复之前开放发送权限。
@MainActor
protocol RouteActivation: PageCompletion {
    func activate(_ token: UUID)
}

/// 泛型参数包含路由本身。即使两个页面都回传 String，也不能借用对方的发送权限。
@MainActor
final class RouteSubscription<Route: CallbackRoute>: RouteActivation {
    var isSubscription: Bool { true }
    var isOpen: Bool { callbacks != nil }
    private enum State {
        case pending
        case active(UUID)
        case closed
    }
    private var state = State.pending
    private var callbacks: Route.Callbacks?
    private var sending = false

    init(_ callbacks: Route.Callbacks) {
        self.callbacks = callbacks
    }

    func activate(_ token: UUID) {
        guard case .pending = state else { return }
        state = .active(token)
    }

    func cancel() {
        // 先关闭权限，再释放闭包。捕获对象的 deinit 可能同步取消同一个请求。
        if case .closed = state { return }
        state = .closed
        callbacks = nil
    }

    /// 只把选中的动作留在当前同步调用栈。计算属性可以在读取时撤销订阅，故调用前再次验证。
    func send(token: UUID, valid: () -> Bool, select: (Route.Callbacks) -> (() -> Void)?) -> Bool {
        guard case .active(token) = state, !sending, let callbacks else { return false }
        sending = true
        defer { sending = false }
        guard let action = select(callbacks), case .active(token) = state, valid() else {
            return false
        }
        action()
        return true
    }
}
