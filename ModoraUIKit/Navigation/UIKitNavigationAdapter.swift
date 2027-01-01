#if canImport(UIKit)
import UIKit
import ModoraPresentation
import ModoraRouter

/// 给已有代理提供轻量事件转发入口，与 manager.attach 共享同一份栈状态。
/// 在窗口挂载完成后调用 attach。代理由宿主持有时，只需在统一改栈出口发送 changed。
@MainActor
public final class UIKitNavigationAdapter: NSObject, UINavigationControllerDelegate {
    public let session: NavigationSession
    private weak var attachment: NavigationAttachment?
    public init(_ session: NavigationSession? = nil) {
        self.session = session ?? NavigationSession()
    }
    @discardableResult
    public func attach(_ controller: UINavigationController, to manager: ModoraManager) -> Bool {
        guard manager.navigator === session,
            manager.attach(controller, observingHostEvents: true),
            manager.navigationAttachment?.session === session
        else { return false }
        attachment = manager.navigationAttachment
        return true
    }
    public func close() { attachment?.close() }
    public func pause() {
        attachment?.suspended = true
    }
    /// 兼容原有宿主的主动核对入口。页面不需要参与。
    public func reconcile() { attachment?.events.changed() }
    public func navigationController(
        _ n: UINavigationController,
        willShow vc: UIViewController,
        animated: Bool
    ) {
        if n === attachment?.nav { reconcile() }
    }
    public func navigationController(
        _ n: UINavigationController,
        didShow vc: UIViewController,
        animated: Bool
    ) {
        if n === attachment?.nav { reconcile() }
    }
}
#endif
