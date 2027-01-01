#if canImport(UIKit)
import UIKit
import ModoraCore
import ModoraPresentation

/// 自动模式观察主循环中的栈变化。宿主模式依赖统一的改栈通知，仅在原生返回等待确认时有限补查。
public enum NavigationSynchronization: Sendable, Equatable {
    case automatic
    case hostEvents
}

extension ModoraManager {
    /// 宿主在选中栈发生变化时调用，页面仍使用原始 open。
    /// 推荐给已有导航事件的宿主。挂窗或选中标签页后绑定，原有改栈出口统一发送 didChangeStack。
    @discardableResult
    public func attach(
        _ navigationController: UINavigationController,
        synchronization: NavigationSynchronization
    ) -> Bool {
        activateNavigationStack(
            navigationController,
            limit: configuration.navigation.maximumHistoryCount,
            synchronization: synchronization
        )
    }
    func activateNavigationStack(
        _ controller: UINavigationController,
        limit: Int,
        synchronization: NavigationSynchronization
    ) -> Bool {
        // 已撤权的审核、旧页面任务和正在断开的窗口不能先切栈再等待会话拒绝绑定。
        // 主动连接场景的请求可能还在队列中，因此按最新请求判断是否正在断开。
        guard acceptsInput, !disconnectRequested, pendingNative == nil,
            let window = controller.viewIfLoaded?.window, window.windowScene != nil,
            VisibleControllerResolver.locate(window)?.navigationController === controller, limit > 0
        else { return false }
        guard let old = navigationAttachment else {
            guard attachInitialStack(controller), let attachment = navigationAttachment else {
                return false
            }
            attachment.limit = limit
            attachment.boundary.apply(synchronization, to: attachment)
            return true
        }
        guard old.window === window, !old.pending, (old.active || presentationID == nil) else {
            return false
        }
        if old.nav === controller, old.active {
            guard old.valid else { return false }
            old.boundary.apply(synchronization, to: old)
            old.suspended = false
            old.events.changed()
            return true
        }
        let existing = NavigationAttachment.owners.object(forKey: controller)
        let attachment = existing ?? NavigationAttachment(window, controller)
        guard
            existing == nil
                || (attachment.manager === self && attachment.valid && !attachment.pending)
        else { return false }
        if existing != nil {
            guard attachment.session.canInspect else { return false }
            attachment.reconcileStack()
            guard attachment.valid, attachment.manager === self, attachment.owns else {
                return false
            }
        }
        guard attachment.acceptsStack else { return false }
        guard
            selectNavigationHost(
                attachment,
                navigator: attachment.session,
                cleanup: { [weak old] in old?.cleanup() }
            )
        else {
            return false
        }
        if !old.active { evictInactiveStack(old) }
        attachment.suspended = false
        // 恢复非活动栈时也要应用本次策略，不能沿用上一次观察器。
        attachment.boundary.apply(synchronization, to: attachment)
        if existing == nil {
            attachment.limit = old.limit
            attachment.bind(self)
        } else {
            attachment.reconcileStack()
        }
        return attachment.valid
    }
    @discardableResult
    /// 便捷模式在主循环即将休眠时核对受管栈，无需替换已有代理。
    public func attach(_ n: UINavigationController) -> Bool {
        attach(n, synchronization: .automatic)
    }
    private func attachInitialStack(_ controller: UINavigationController) -> Bool {
        guard let window = controller.viewIfLoaded?.window, window.windowScene != nil,
            window.rootViewController != nil,
            NavigationAttachment.owners.object(forKey: controller) == nil
        else { return false }
        // 先验证会话归属。若另一个窗口正在使用会话，不得安装后再清空构造时传入的导航器。
        let original = navigator
        let session = (original as? NavigationSession) ?? NavigationSession()
        guard session.manager == nil || session.manager === self else { return false }
        let attachment = NavigationAttachment(window, controller, session: session)
        guard attachment.acceptsStack else { return false }
        guard installNavigationHost(attachment.session, holder: attachment) else { return false }
        attachment.bind(self)
        guard attachment.active, attachment.owns else {
            detachNavigationHost(attachment, restoring: original)
            return false
        }
        return true
    }
    var navigationAttachment: NavigationAttachment? { hostAttachment as? NavigationAttachment }
    /// 撤销本窗口全部受管栈。其他管理器的窗口不受影响。
    public func detach() async {
        releaseInactiveStacks()
        guard let attachment = navigationAttachment else { return }
        attachment.close()
        await waitUntilIdle()
        detachNavigationHost(attachment)
        // 仅在已挂窗、没有转场的旧宿主上完成本次同步移除的布局，避免立即重绑读到尚未挂载的根页。
        if let controller = attachment.nav, controller.transitionCoordinator == nil,
            controller.viewIfLoaded?.window === attachment.window,
            attachment.window != nil, NavigationAttachment.owners.object(forKey: controller) == nil
        {
            controller.viewIfLoaded?.layoutIfNeeded()
        }
    }
}

#endif
