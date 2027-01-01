import Foundation

/// 页面结果的等待期独立于事务。Core 只负责撤销，结果类型由 Router 校验。
@MainActor
package protocol PageCompletion: AnyObject {
    func cancel()
    var isSubscription: Bool { get }
    var isOpen: Bool { get }
}
package extension PageCompletion {
    var isSubscription: Bool { false }
    var isOpen: Bool { true }
}
extension ModoraManager {
    /// 先摘除再清理，防止释放捕获对象时同步重入。结果等待仍遵循原有的页面切换顺序。
    package func invalidatePageSubscription() {
        guard let item = pageCompletion, item.isSubscription else { return }
        pageCompletion = nil
        item.cancel()
    }
}

extension ModoraManager {
    /// 宿主在原生返回真正完成后调用。交互式转场被取消时无需通知，过期令牌会被忽略。
    public func presentationDidDismiss(_ token: UUID) {
        guard retentionDepth == 0, presentation?.token == token else { return }
        confirmPhysicalPop(token, target: history.entries.last?.token)
    }
}
