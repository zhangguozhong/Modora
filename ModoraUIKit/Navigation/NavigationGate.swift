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
    public func changed(in navigationController: UINavigationController) {
        guard let owner = NavigationAttachment.owners.object(forKey: navigationController),
            owner.manager === manager
        else { return }
        owner.events.changed()
    }
    private func current(_ l: NavigationAttachment, _ n: UINavigationController) -> Bool {
        guard l.manager === manager, manager.navigationAttachment === l, l.valid, !l.suspended,
            manager.sceneActivationState == .foregroundActive,
            let w = l.window, VisibleController.locate(w) === n.topViewController
        else { return false }
        l.events.changed()
        // 宿主覆盖可以暂时出现在受管区段上方。前缀缺失或被替换时先拒绝这次写入，
        // 让已安排的栈核对处理真实结果，避免旧任务在已改变的区段上继续改栈。
        if !l.pending && !l.managed.isEmpty {
            guard manager.navigationReceipt != nil,
                n.viewControllers.lazy.map(ObjectIdentifier.init).starts(with: l.expected)
            else { return false }
        }
        return true
    }
    public func push(_ page: UIViewController, in n: UINavigationController) -> Bool {
        guard let l = NavigationAttachment.owners.object(forKey: n) else {
            return !NavigationAttachment.wasRevoked(page, in: n)
        }
        guard current(l, n), !n.viewControllers.contains(where: { $0 === page }),
            !l.rejected.contains(page)
        else { return false }
        if !l.pending && !l.managed.isEmpty
            && (manager.visibleIsProtected || !manager.permitsBackMenu)
        {
            return false
        }
        if l.pending {
            return l.operation != nil && l.staged?.last == ObjectIdentifier(page)
                && manager.permitsDelayedWrite
                && n.viewControllers.map(ObjectIdentifier.init) == l.expected
        }
        return true
    }
    public func pop(in n: UINavigationController) -> Bool {
        guard let l = NavigationAttachment.owners.object(forKey: n) else { return true }
        guard current(l, n), !l.pending, n.viewControllers.count > 1, let top = n.topViewController
        else { return false }
        guard l.managed.contains(ObjectIdentifier(top)) else { return !manager.visibleIsProtected }
        guard manager.currentPage as? UIViewController === top,
            n.viewControllers.map(ObjectIdentifier.init) == l.expected
        else { return false }
        guard let row = manager.retainedPresentations.last else {
            guard manager.allowsNativeExit else { return false }
            l.boundary.watchPop(l, top)
            return true
        }
        guard
            (row.page as? UIViewController) === n.viewControllers.dropLast().last
                && manager.allowsNativeBack(to: row.token, protectingContent: false)
        else { return false }
        l.boundary.watchPop(l, top)
        return true
    }
}
extension NavigationGate {
    // 项目开放批量返回时，在实际批量方法里也要提供目标；单步 pop 不能代表该调用。
    public func pop(to destination: UIViewController?, in n: UINavigationController) -> Bool {
        guard let l = NavigationAttachment.owners.object(forKey: n) else { return true }
        guard let destination, current(l, n), !l.pending, let top = n.topViewController,
            let i = n.viewControllers.firstIndex(where: { $0 === destination }),
            i < n.viewControllers.count - 1
        else { return false }
        let ids = n.viewControllers.map(ObjectIdentifier.init)
        if !ids.dropFirst(i + 1).contains(where: l.managed.contains) {
            return !manager.visibleIsProtected
        }
        guard ids == l.expected, manager.currentPage as? UIViewController === top else {
            return false
        }
        if let row = manager.retainedPresentations.first(where: {
            ($0.page as? UIViewController) === destination
        }) {
            guard manager.allowsNativeBack(to: row.token, protectingContent: false) else {
                return false
            }
        } else {
            guard manager.allowsNativeExit, i == l.prefix.count - 1 else { return false }
        }
        l.boundary.watchPop(l, top)
        return true
    }
}
#endif
