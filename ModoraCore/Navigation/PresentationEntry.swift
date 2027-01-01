import Foundation
/// 保留页只拥有本次访问的展示、页面资源和交互。接收方按访问令牌关联，禁止由闭包内容推断。
@MainActor
package struct PresentationEntry {
    package let view: ModulePresentation
    package let scope: ResourceScope?
    package let receiver: UUID?
    package let reply: PageCompletion?
    package init(
        view: ModulePresentation,
        scope: ResourceScope?,
        reply: PageCompletion?,
        receiver: UUID?
    ) {
        self.receiver = receiver
        self.view = view
        self.scope = scope
        self.reply = reply
    }
    /// 调用前必须先从活动栈或保活历史移除页面。取消回调可能同步重入，
    /// 因此只遍历已经交出的快照，按栈顶到栈底逐一取消交互，再释放该页作用域。
    static func releaseInReverseOrder(_ pages: [PresentationEntry]) {
        for page in pages.reversed() {
            page.reply?.cancel()
            page.scope?.release()
        }
    }

    func uses(_ ids: Set<ObjectIdentifier>) -> Bool {
        ids.contains(view.id) || scope?.providers.isDisjoint(with: ids) == false
    }
}
/// 普通子任务继承值类型凭据，不会延长窗口、页面或服务的生命期。
package enum PageActivation {
    @TaskLocal
    package static var epoch: UUID?
}
