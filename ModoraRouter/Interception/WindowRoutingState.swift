import ModoraCore

/// 状态跟随管理器，切换用户或替换策略不会清空尚未结束的任务计数。
/// 分组、凭证与路由仍归当前策略所有，额度对象没有反向引用，旧任务只能归还自己的额度。
@MainActor
final class WindowRoutingState {
    let checks = ReviewTaskBudget()
    let requirements = ReviewTaskBudget()
    lazy var requestCoalescer = RouteRequestCoalescer()

    static func shared(in manager: ModoraManager) -> WindowRoutingState {
        if let state = manager.windowRoutingState as? WindowRoutingState { return state }
        let state = WindowRoutingState()
        manager.windowRoutingState = state
        return state
    }
}

/// 审核和条件处理分别计数。主执行器串行执行检查与占用，只有任务退出才释放。
@MainActor
final class ReviewTaskBudget {
    private var count = 0
    func available(_ limit: Int) -> Bool { count < limit }
    func acquire(_ limit: Int) -> Bool {
        guard available(limit) else { return false }
        count += 1
        return true
    }
    func release() { count -= 1 }
}
