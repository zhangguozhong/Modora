#if canImport(UIKit)
import UIKit
import ModoraPresentation

/// 所有检查都由事件启动，且只在当前绑定有效时运行。
@MainActor
final class StackEvents: NSObject, UINavigationControllerDelegate {
    weak var owner: NavigationAttachment?
    private weak var observedTransition: AnyObject?
    private var bindingObserver: AttachmentProbe?
    func navigationController(
        _ navigationController: UINavigationController,
        didShow viewController: UIViewController,
        animated: Bool
    ) {
        if navigationController === owner?.nav { changed() }
    }
    private var ticket = UUID()
    private var drain: Task<Void, Never>?
    private(set) var revision: UInt64 = 0
    func install(_ lease: NavigationAttachment) {
        owner = lease
        if lease.nav?.delegate == nil { lease.nav?.delegate = self }
        let epoch = ticket
        if let view = lease.nav?.viewIfLoaded {
            bindingObserver = AttachmentProbe.attach(to: view) { [weak self] in self?.signal(epoch)
            }
        }
        let hub = NotificationCenter.default
        hub.addObserver(
            self,
            selector: #selector(wake),
            name: UIWindow.didBecomeHiddenNotification,
            object: lease.window
        )
        // 场景事件限定在原窗口。内存警告属于进程，所有绑定各自检查自己的区段。
        // 统一进入已有的合并队列，不在系统通知栈里直接销毁页面或抢占转场。
        for name in [
            UIScene.willEnterForegroundNotification, UIScene.didActivateNotification,
            UIScene.didDisconnectNotification
        ] {
            hub.addObserver(self, selector: #selector(wake), name: name, object: lease.scene)
        }
        hub.addObserver(
            self,
            selector: #selector(wake),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
    }
    @objc
    private func wake(_ notification: Notification) {
        if notification.name == UIScene.didDisconnectNotification {
            owner?.close()
            return
        }
        if notification.name == UIApplication.didReceiveMemoryWarningNotification,
            owner?.needsStackObservation != true
        {
            return
        }
        signal(ticket)
    }
    func stop() {
        ticket = UUID()
        drain?.cancel()
        drain = nil
        NotificationCenter.default.removeObserver(self)
        if owner?.nav?.delegate === self { owner?.nav?.delegate = nil }
        bindingObserver?.removeFromSuperview()
        bindingObserver = nil
        observedTransition = nil
        owner = nil
    }
    func changed() { signal(ticket) }
    private func signal(_ epoch: UUID) {
        guard ticket == epoch, owner?.active == true else { return }
        revision &+= 1
        guard drain == nil else { return }
        drain = Task.detached { [weak self] in await self?.performDrain(epoch) }
    }
    private func performDrain(_ epoch: UUID) async {
        defer { if self.ticket == epoch { self.drain = nil } }
        while self.ticket == epoch, !Task.isCancelled {
            let latest = self.revision
            await self.inspect(epoch)
            if self.revision == latest { break }
            await Task.yield()
        }
    }
    private func inspect(_ epoch: UUID) async {

        // 只补查转场注册失败或主队列尚未稳定的情况。没有新事件时不再唤醒。
        let attempts = 0...3
        for attempt in attempts {
            if attempt > 0 { await Task.yield() }
            guard epoch == ticket, !Task.isCancelled, let attachment = owner, attachment.active
            else { return }
            // 不跨等待保留宿主。控制器本身消失也必须清理原会话，close 按原绑定标识校验。
            guard let navigationController = attachment.nav else {
                attachment.close()
                return
            }
            guard attachment.owns else { return }
            if let ownerManager = attachment.manager,
                ownerManager.navigationAttachment !== attachment, attachment.valid,
                let hostWindow = attachment.window,
                VisibleControllerResolver.locate(hostWindow)?.navigationController
                    === navigationController
            {
                _ = ownerManager.activateNavigationStack(
                    navigationController,
                    limit: attachment.limit,
                    synchronization: attachment.boundary.synchronization
                )
            }
            if !attachment.hasHost {
                attachment.close()
                return
            }
            if !attachment.session.canInspect, let key = attachment.key,
                attachment.session.whenSettled(key, notify: { [weak self] in self?.signal(epoch) })
            {
                return
            }
            if let coordinator = navigationController.transitionCoordinator {
                if observedTransition === coordinator { continue }
                let accepted = coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    Task { @MainActor in self?.signal(epoch) }
                }
                if accepted {
                    observedTransition = coordinator
                    return
                }
                continue
            }
            observedTransition = nil
            guard attachment.session.canInspect, !attachment.pending else { continue }
            attachment.reconcileStack()
            return
        }
    }
}

/// 仅监听视图进入或离开窗口。不包裹控制器，不参与布局、响应链或交互。
@MainActor
final class AttachmentProbe: UIView {
    private var changed: (() -> Void)?
    static func attach(to view: UIView, _ notify: @escaping () -> Void) -> AttachmentProbe {
        let marker = AttachmentProbe(frame: .zero)
        marker.isHidden = true
        marker.isUserInteractionEnabled = false
        view.addSubview(marker)
        marker.changed = notify
        return marker
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        changed?()
    }
}
#endif
