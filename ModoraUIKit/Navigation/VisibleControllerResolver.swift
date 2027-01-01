#if canImport(UIKit)
import UIKit

@MainActor
enum VisibleControllerResolver {
    /// 只在给定窗口内沿已知容器查找。转场未完成或无法唯一确定可见页面时拒绝猜测。
    static func locate(_ hostWindow: UIWindow) -> UIViewController? {
        guard !hostWindow.isHidden, let root = hostWindow.rootViewController else { return nil }
        var current = root, seen = Set<ObjectIdentifier>()
        while seen.insert(ObjectIdentifier(current)).inserted {
            guard !current.isBeingDismissed, !current.isBeingPresented,
                current.transitionCoordinator == nil
            else { return nil }
            if let modal = current.presentedViewController {
                current = modal
                continue
            }
            if let tabs = current as? UITabBarController,
                let viewController = tabs.selectedViewController
            {
                current = viewController
                continue
            }
            if let navigationController = current as? UINavigationController,
                let viewController = navigationController.visibleViewController
            {
                current = viewController
                continue
            }
            if current is UISplitViewController || current is UIAlertController { return nil }
            guard current.viewIfLoaded?.window === hostWindow else { return nil }
            return current
        }
        return nil
    }
}
#endif
