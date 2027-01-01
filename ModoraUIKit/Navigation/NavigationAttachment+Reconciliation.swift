#if canImport(UIKit)
import ModoraCore
import UIKit
import ModoraRouter
import ModoraPresentation

extension NavigationAttachment {
    func updateBackNavigationPolicy() {
        guard !pending, valid, let ownerManager = manager, let navigationController = nav,
            let top = navigationController.topViewController,
            top === (ownerManager.currentPage as? VC)
        else { return }
        let safe =
            ownerManager.permitsBackMenu
            && (ownerManager.retainedPresentations.last.map {
                ownerManager.allowsNativeBack(to: $0.token, protectingContent: false)
            } ?? ownerManager.allowsNativeExit)
        top.navigationItem.hidesBackButton = !safe
        navigationController.interactivePopGestureRecognizer?.isEnabled = safe && (gesture ?? true)
    }

    func reconcile(_ navigationController: UINavigationController) -> Bool {
        guard let key, let ownerManager = manager, let current = ownerManager.presentationID,
            let top = ownerManager.currentPage as? VC,
            navigationController.topViewController === top
        else { return false }
        let pages = ownerManager.retainedPresentations.compactMap { $0.page as? VC } + [top]
        let base = ownerManager.retainedPresentations.map { $0.token } + [current]
        guard pages.count == base.count, expected == prefix + pages.map(ObjectIdentifier.init)
        else { return false }
        let physical = navigationController.viewControllers.map(ObjectIdentifier.init)
        guard physical.starts(with: prefix) else { return false }
        guard Set(pages.map(ObjectIdentifier.init)).count == pages.count else { return false }
        let index = Dictionary(uniqueKeysWithValues: zip(pages.map(ObjectIdentifier.init), base))
        let next = physical.dropFirst(prefix.count).compactMap { index[$0] }
        guard next.count + prefix.count == physical.count else { return false }
        pending = true
        defer { pending = false }
        guard session.prune(key, base: base, to: next), active else { return false }
        expected = physical
        managed.formIntersection(physical)
        return true
    }
    /// 按实例身份核对受管连续区段。隐藏栈只能裁剪自己的历史，不能结算前台栈请求。
    func reconcileStack() {
        if active, !pending, owns, let navigationController = nav,
            navigationController.transitionCoordinator == nil
        {
            let stack = navigationController.viewControllers
            if !stack.isEmpty && managed.isEmpty && !stack.contains(where: rejected.contains) {
                prefix = stack.map(ObjectIdentifier.init)
                expected = prefix
            }
            let keep = stack.filter { !rejected.contains($0) }
            if keep.count != stack.count && !keep.isEmpty {
                navigationController.setViewControllers(keep, animated: false)
                if navigationController.viewControllers.elementsEqual(keep, by: { $0 === $1 }) {
                    events.changed()
                    return
                }
                close()
                return
            }
        }
        if let ownerManager = manager, ownerManager.navigationAttachment !== self {
            guard hasHost, let navigationController = nav else {
                ownerManager.evictInactiveStack(self)
                return
            }
            let ids = navigationController.viewControllers.map(ObjectIdentifier.init)
            if ids != expected && !ids.starts(with: expected) {
                if ids.starts(with: prefix),
                    ownerManager.trimInactiveStack(
                        self,
                        keeping: Array(ids.dropFirst(prefix.count))
                    )
                {
                    expected = ids
                    managed.formIntersection(ids)
                } else {
                    ownerManager.evictInactiveStack(self)
                }
            }
            return
        }
        guard active, !pending, nav?.transitionCoordinator == nil else { return }
        guard hasHost, let navigationController = nav else {
            close()
            return
        }
        updateBackNavigationPolicy()
        let physical = navigationController.viewControllers.map(ObjectIdentifier.init)
        guard physical == expected || session.canInspect else {
            events.changed()
            return
        }
        if physical != expected {
            if physical == prefix && !managed.isEmpty && manager?.allowsNativeExit == true, let key
            {
                session.departed(key)
                return
            }
            // 宿主另加的原生页只暂停原访问，不能反过来删除已有业务历史。
            if physical.starts(with: expected) && physical.count > expected.count { return }
        }
        if physical.count > prefix.count, physical.count < expected.count,
            expected.starts(with: physical), let ownerManager = manager,
            let entry = ownerManager.retainedPresentations.first(where: {
                ($0.page as? VC) === navigationController.topViewController
            }),
            let receipt = ownerManager.navigationReceipt,
            ownerManager.allowsNativeBack(to: entry.token, protectingContent: false)
        {
            expected = physical
            managed.formIntersection(physical)
            // 系统已改变物理栈，立即撤销原顶页。复核失败时由原生回执失败路径清理。
            ownerManager.confirmNavigationDismissal(receipt, returningTo: entry.token)
            return
        }

        if physical != expected && !reconcile(navigationController), let key {
            session.externalExit(key)
        }
    }
}
#endif
