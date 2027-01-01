#if canImport(UIKit)
import UIKit
import ModoraCore
import ModoraPresentation
import ModoraRouter

extension ModoraManager {
    public var navigation: NavigationGate { NavigationGate(manager: self) }
}
/// 同步校验当前操作。事件进入主执行器后核对实际结果，放行本身不提交事务。
@MainActor
public struct NavigationGate {
    let manager: ModoraManager
    /// 宿主在真实写入后发送事件。合并同一主循环的重复信号，迟到通知只核对当前实际栈。
    public func didChangeStack(in navigationController: UINavigationController) {
        guard let owner = NavigationAttachment.owners.object(forKey: navigationController),
            owner.manager === manager
        else { return }
        owner.events.changed()
    }
    private func isCurrentStack(
        _ attachment: NavigationAttachment,
        _ navigationController: UINavigationController
    ) -> Bool {
        guard attachment.manager === manager, manager.navigationAttachment === attachment,
            attachment.valid, !attachment.suspended,
            manager.sceneActivationState == .foregroundActive,
            let hostWindow = attachment.window,
            VisibleControllerResolver.locate(hostWindow) === navigationController.topViewController
        else { return false }
        attachment.events.changed()
        // 宿主覆盖可以暂时出现在受管区段上方。前缀缺失或被替换时先拒绝这次写入，
        // 让已安排的栈核对处理真实结果，避免旧任务在已改变的区段上继续改栈。
        if !attachment.pending && !attachment.managed.isEmpty {
            guard manager.navigationReceipt != nil,
                navigationController.viewControllers.lazy.map(ObjectIdentifier.init).starts(
                    with: attachment.expected
                )
            else { return false }
        }
        return true
    }
    /// 紧邻原生 push 调用。仅允许当前会话仍有效的候选页，不执行入栈，也不缓存放行结果。
    public func shouldPush(
        _ page: UIViewController,
        in navigationController: UINavigationController
    ) -> Bool {
        guard let attachment = NavigationAttachment.owners.object(forKey: navigationController)
        else {
            return !NavigationAttachment.wasRevoked(page, in: navigationController)
        }
        guard isCurrentStack(attachment, navigationController),
            !navigationController.viewControllers.contains(where: { $0 === page }),
            !attachment.rejected.contains(page)
        else { return false }
        if !attachment.pending && !attachment.managed.isEmpty
            && (manager.visibleIsProtected || !manager.permitsBackMenu)
        {
            return false
        }
        if attachment.pending {
            guard let staged = attachment.staged else { return false }
            return attachment.operation != nil && staged.last == ObjectIdentifier(page)
                && manager.permitsDelayedWrite
                && navigationController.viewControllers.map(ObjectIdentifier.init)
                    == Array(staged.dropLast())
        }
        return true
    }
    /// 单步返回放行后登记有限补查。转场可能取消，实际出栈以宿主事件和最终栈为准。
    public func shouldPop(in navigationController: UINavigationController) -> Bool {
        guard let attachment = NavigationAttachment.owners.object(forKey: navigationController)
        else { return true }
        guard isCurrentStack(attachment, navigationController), !attachment.pending,
            navigationController.viewControllers.count > 1,
            let top = navigationController.topViewController
        else { return false }
        guard attachment.managed.contains(ObjectIdentifier(top)) else {
            return !manager.visibleIsProtected
        }
        guard manager.currentPage as? UIViewController === top,
            navigationController.viewControllers.map(ObjectIdentifier.init) == attachment.expected
        else { return false }
        guard let entry = manager.retainedPresentations.last else {
            guard manager.allowsNativeExit else { return false }
            attachment.boundary.watchPop(attachment, top)
            return true
        }
        guard
            (entry.page as? UIViewController)
                === navigationController.viewControllers.dropLast().last(where: {
                    attachment.managed.contains(ObjectIdentifier($0))
                })
                && manager.allowsNativeBack(to: entry.token, protectingContent: false)
        else { return false }
        attachment.boundary.watchPop(attachment, top)
        return true
    }
}
extension NavigationGate {
    /// 项目开放批量返回时，在实际批量方法里也要提供目标；单步 pop 不能代表该调用。
    public func shouldPop(
        to destination: UIViewController?,
        in navigationController: UINavigationController
    ) -> Bool {
        guard let attachment = NavigationAttachment.owners.object(forKey: navigationController)
        else { return true }
        guard let destination, isCurrentStack(attachment, navigationController),
            !attachment.pending, let top = navigationController.topViewController,
            let destinationIndex = navigationController.viewControllers.firstIndex(where: {
                $0 === destination
            }),
            destinationIndex < navigationController.viewControllers.count - 1
        else { return false }
        let ids = navigationController.viewControllers.map(ObjectIdentifier.init)
        if !ids.dropFirst(destinationIndex + 1).contains(where: attachment.managed.contains) {
            return !manager.visibleIsProtected
        }
        guard ids == attachment.expected, manager.currentPage as? UIViewController === top else {
            return false
        }
        if let entry = manager.retainedPresentations.first(where: {
            ($0.page as? UIViewController) === destination
        }) {
            guard manager.allowsNativeBack(to: entry.token, protectingContent: false) else {
                return false
            }
        } else {
            guard manager.allowsNativeExit, destinationIndex == attachment.prefix.count - 1 else {
                return false
            }
        }
        attachment.boundary.watchPop(attachment, top)
        return true
    }
}
#endif
