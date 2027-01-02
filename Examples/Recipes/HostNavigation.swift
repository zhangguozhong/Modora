import Modora
import UIKit

/// 将覆盖方法合并到已有的导航子类即可。一个窗口持有一个管理器，各 Tab 分别绑定自己的栈。
@MainActor
final class HostNavigation: UINavigationController {
    private weak var modora: ModoraManager?

    private(set) var bindingID: UUID?

    /// Tab 离开或窗口解绑之前同步撤销旧操作。切换 Tab 时保留原有改栈通知。
    func deactivate() {
        bindingID = nil
    }

    /// 根控制器挂窗、所在 Tab 被选中后，首次打开跨模块路由前调用。失败时不要继续提交。
    func activate(in manager: ModoraManager) -> Bool {
        deactivate()
        guard manager.attach(self, synchronization: .hostEvents) else { return false }
        modora = manager
        bindingID = UUID()
        return true
    }

    override func pushViewController(_ page: UIViewController, animated: Bool) {
        guard modora?.navigation.shouldPush(page, in: self) != false else { return }
        super.pushViewController(page, animated: animated)
        modora?.navigation.didChangeStack(in: self)
    }

    override func popViewController(animated: Bool) -> UIViewController? {
        guard modora?.navigation.shouldPop(in: self) != false else { return nil }
        defer { modora?.navigation.didChangeStack(in: self) }
        return super.popViewController(animated: animated)
    }

    override func popToViewController(
        _ page: UIViewController,
        animated: Bool
    ) -> [UIViewController]? {
        guard modora?.navigation.shouldPop(to: page, in: self) != false else { return nil }
        defer { modora?.navigation.didChangeStack(in: self) }
        return super.popToViewController(page, animated: animated)
    }

    override func popToRootViewController(animated: Bool) -> [UIViewController]? {
        guard let root = viewControllers.first,
            modora?.navigation.shouldPop(to: root, in: self) != false
        else { return nil }
        defer { modora?.navigation.didChangeStack(in: self) }
        return super.popToRootViewController(animated: animated)
    }

    /// 即使仅替换中间页也需要通知。这里只同步已发生的写入，不给任意改栈授予返回权限。
    override func setViewControllers(_ pages: [UIViewController], animated: Bool) {
        super.setViewControllers(pages, animated: animated)
        modora?.navigation.didChangeStack(in: self)
    }

    /// 延迟返回必须由业务方确认原始意图。操作只针对发起时的具体页面和当前窗口。
    /// 页面可能退出后再次成为栈顶，因此还要检查调用方提供的本次请求是否仍有效。
    /// 默认导航栈是 Tab 的直接子控制器。已有外层容器时，由宿主同步确认当前选中的区段。
    /// 自定义判断仅代替 Tab 身份比较，不能跳过绑定代次、页面身份和框架返回审核。
    func popIfCurrent(
        _ page: UIViewController,
        binding: UUID,
        isSelected: (() -> Bool)? = nil,
        stillWanted: () -> Bool
    ) {
        let selected =
            isSelected?()
            ?? (tabBarController == nil || tabBarController?.selectedViewController === self)
        guard stillWanted(), binding == bindingID, modora != nil,
            presentedViewController == nil, visibleViewController === page,
            selected,
            topViewController === page,
            transitionCoordinator == nil,
            viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
        else { return }
        _ = popViewController(animated: true)
    }
}
