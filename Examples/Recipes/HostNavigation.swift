import Modora
import UIKit

/// 将覆盖方法合并到已有的导航子类即可。一个窗口持有一个管理器，各 Tab 分别绑定自己的栈。
@MainActor
final class HostNavigation: UINavigationController {
    private weak var modora: ModoraManager?

    /// 根控制器挂窗、所在 Tab 被选中后，首次打开跨模块路由前调用。失败时不要继续提交。
    func activate(in manager: ModoraManager) -> Bool {
        guard manager.attach(self, synchronization: .hostEvents) else { return false }
        modora = manager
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
    func popIfCurrent(_ page: UIViewController, stillWanted: () -> Bool) {
        guard stillWanted(), modora != nil, topViewController === page,
            transitionCoordinator == nil,
            viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
        else { return }
        _ = popViewController(animated: true)
    }
}
