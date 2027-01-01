#if canImport(UIKit)
import ModoraCore
import UIKit
import ModoraRouter
import ModoraPresentation

/// 每个物理栈一份绑定。持有者是窗口管理器，控制器、窗口和场景仅弱引用，避免退出后循环持有。
@MainActor
final class NavigationAttachment {
    typealias VC = UIViewController
    weak var window: UIWindow?
    weak var root: VC?
    weak var scene: UIWindowScene?
    weak var nav: UINavigationController?
    static let owners = NSMapTable<UINavigationController, NavigationAttachment>.weakToWeakObjects()
    weak var manager: ModoraManager?
    // 登录会话重置撤销页面和任务，但不替换窗口。连接身份单独校验，
    // 同一系统会话标识重新连接也不能继承旧绑定。
    private var connection: SceneContext?
    var staged: [ObjectIdentifier]?
    var operation: UUID?
    /// 宿主暂时停止展示时保留原控制器身份，但拒绝导航、任务和结果回传。
    var suspended = false
    var active = true
    var owns: Bool {
        if let nav { return Self.owners.object(forKey: nav) === self }
        return false
    }
    var proof: Bool {
        guard valid, !suspended, !pending, let hostWindow = window, let navigationController = nav
        else { return false }
        let matches = navigationController.viewControllers.map(ObjectIdentifier.init) == expected
        if !matches { events.changed() }
        return matches
            && VisibleControllerResolver.locate(hostWindow)
                === navigationController.topViewController
    }
    let events = StackEvents()
    var prefix = [ObjectIdentifier]()
    var pending = false
    var limit = Int.max
    var animate = true
    var closing = false
    var key: UUID?
    var expected = [ObjectIdentifier]()
    var transitionBudget: TimeInterval { session.transitionLimit }
    let boundary = StackObservation()
    // 被宿主异步保存、但已撤销的候选只能弱追踪。系统迟到地展示时仅剔除同一实例。
    private static var revokedKey: UInt8 = 0
    /// 宿主解绑后仍可能收到旧 Hook 保存的候选。只读原栈上的弱记录，不创建全局黑名单。
    static func wasRevoked(_ page: VC, in nav: UINavigationController) -> Bool {
        let pages = objc_getAssociatedObject(nav, &revokedKey) as? NSHashTable<VC>
        return pages?.contains(page) == true
    }
    let rejected: NSHashTable<UIViewController>
    var acceptsStack: Bool {
        guard let navigationController = nav, !navigationController.viewControllers.isEmpty else {
            return false
        }
        return !navigationController.viewControllers.contains(where: rejected.contains)
    }
    var needsStackObservation: Bool { !managed.isEmpty || rejected.anyObject != nil }
    var managed = Set<ObjectIdentifier>() { didSet { boundary.update(self) } }
    let session: NavigationSession
    let gesture: Bool?
    init(
        _ hostWindow: UIWindow,
        _ navigationController: UINavigationController,
        session: NavigationSession? = nil
    ) {
        self.session = session ?? NavigationSession()
        window = hostWindow
        // 弱集合与原导航控制器同寿命。离开该栈后，不再通过全局表跟踪撤销过的页面。
        rejected =
            (objc_getAssociatedObject(navigationController, &Self.revokedKey)
                as? NSHashTable<UIViewController>)
            ?? NSHashTable<UIViewController>(options: [.weakMemory, .objectPointerPersonality])
        objc_setAssociatedObject(
            navigationController,
            &Self.revokedKey,
            rejected,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        root = hostWindow.rootViewController
        scene = hostWindow.windowScene
        nav = navigationController
        gesture = navigationController.interactivePopGestureRecognizer?.isEnabled
        expected = navigationController.viewControllers.map(ObjectIdentifier.init)
    }
    /// 显示层级与会话归属分开。切换 Tab 或临时全屏覆盖可能令视图离窗。
    var hasHost: Bool {
        guard owns, let manager, !manager.isDisconnected, active,
            connection.map(manager.isCurrentScene) ?? (manager.requestedSceneContext == nil),
            let window, let scene, window.windowScene === scene, !window.isHidden,
            let root, window.rootViewController === root, let navigationController = nav
        else { return false }
        var cursor: UIViewController? = navigationController
        while let current = cursor {
            if current === root { return true }
            cursor = current.parent ?? current.presentingViewController
        }
        return false
    }
    var valid: Bool { hasHost && nav?.viewIfLoaded?.window === window }
    func bind(_ ownerManager: ModoraManager) {
        guard let navigationController = nav,
            Self.owners.object(forKey: navigationController) == nil
        else {
            active = false
            return
        }
        prefix = navigationController.viewControllers.map(ObjectIdentifier.init)
        manager = ownerManager
        connection = ownerManager.requestedSceneContext
        Self.owners.setObject(self, forKey: navigationController)
        key = session.bind(ownerManager) { [weak self] frame in
            guard let self else { return }
            guard let frame else {
                self.cleanup()
                return
            }
            self.updateBackNavigationPolicy()
            // 卸载中间页面可能只缩短历史而不改变栈顶。只移除能证明属于本次
            // 快照的旧控制器，保留原生中间页面，不能按数组长度直接截断。
            if !self.pending, self.owns, let nav = self.nav, let m = self.manager,
                !frame.ids.isEmpty, frame.ids.count < self.managed.count,
                m.navigationAttachment === self, frame.ids.last == m.presentationID,
                let top = m.currentPage as? VC
            {
                let pages = m.retainedPresentations.compactMap { $0.page as? VC } + [top]
                let keep = pages.map(ObjectIdentifier.init)
                let removed = self.managed.subtracting(keep)
                if keep.count == frame.ids.count,
                    self.expected.filter(self.managed.contains).filter({ !removed.contains($0) })
                        == keep
                {
                    for page in nav.viewControllers where removed.contains(ObjectIdentifier(page)) {
                        self.rejected.add(page)
                    }
                    self.managed.subtract(removed)
                    self.expected.removeAll(where: removed.contains)
                    self.prefix = Array(self.expected.prefix(while: { !self.managed.contains($0) }))
                    self.events.changed()
                }
            }
            if frame.ids.isEmpty && !self.pending && self.owns, let nav = self.nav {
                let keep = nav.viewControllers.filter {
                    !self.managed.contains(ObjectIdentifier($0))
                }
                if !keep.isEmpty && keep.count != nav.viewControllers.count {
                    nav.setViewControllers(keep, animated: false)
                }
                guard !keep.isEmpty, nav.viewControllers.elementsEqual(keep, by: { $0 === $1 })
                else {
                    self.close()
                    return
                }
                self.expected = keep.map(ObjectIdentifier.init)
                self.prefix = self.expected
                // 仅当受管区段刚刚退出时归还手势，避免空栈刷新覆盖宿主后续设置。
                if !self.managed.isEmpty, let gesture = self.gesture {
                    nav.interactivePopGestureRecognizer?.isEnabled = gesture
                }
                self.managed = []
            }
        }
        guard key != nil else {
            cleanup()
            return
        }
        session.validateHost = { [weak self] in
            guard let self, self.valid, !self.suspended, let hostWindow = self.window,
                let navigationController = self.nav
            else { return false }
            return navigationController.viewControllers.map(ObjectIdentifier.init) == self.staged
                && VisibleControllerResolver.locate(hostWindow)
                    === navigationController.topViewController
        }
        session.captureNative = { [weak self] in
            guard let self, let nav = self.nav, let top = nav.topViewController,
                let window = self.window,
                !self.managed.isEmpty, !self.managed.contains(ObjectIdentifier(top)),
                !self.pending
            else { return nil }
            guard self.valid, !self.suspended, VisibleControllerResolver.locate(window) === top
            else { return { false } }
            let base = nav.viewControllers.map(ObjectIdentifier.init)
            guard base.starts(with: self.expected) else { return nil }
            return { [weak self, weak nav, weak top] in
                guard let self, let nav, let top, let window = self.window else { return false }
                return self.valid && !self.pending && !self.suspended
                    && nav.topViewController === top
                    && VisibleControllerResolver.locate(window) === top
                    && nav.viewControllers.map(ObjectIdentifier.init) == base
            }
        }
        session.hostProof = { [weak self] in self?.proof == true }
        session.prepareHost = { [weak self] value in
            guard let self, let page = value as? VC else { throw CancellationError() }
            return try await self.stage(page)
        }
        session.checkpoint = { [weak self] in self?.reconcileStack() }
        events.install(self)
        session.sync()
    }
    /// 先撤销观察和事件权限。只有当前所有者才能清理宿主栈及恢复手势。
    func cleanup() {
        boundary.stop()
        events.stop()
        active = false
        guard owns, let navigationController = nav else { return }
        defer { if !pending { Self.owners.removeObject(forKey: navigationController) } }
        if !pending {
            // 即使宿主吞写或稍后重放，已退役实例也不再属于可接管的原生前缀。
            let stack = navigationController.viewControllers
            for page in stack where managed.contains(ObjectIdentifier(page)) { rejected.add(page) }
            let keep = stack.filter { !rejected.contains($0) }
            if !keep.isEmpty && keep.count != stack.count {
                navigationController.setViewControllers(keep, animated: false)
            }
        }
        if let gesture { navigationController.interactivePopGestureRecognizer?.isEnabled = gesture }
    }
    func close() {
        if let ownerManager = manager, ownerManager.navigationAttachment !== self {
            ownerManager.evictInactiveStack(self)
            return
        }
        guard active else { return }
        // 正在转场时立即撤权，待 UIKit 确认后再动栈。超时仍由核心取消。
        if pending && nav?.transitionCoordinator != nil {
            active = false
            closing = true
            return
        }
        cleanup()
        if let key { session.close(key) }
    }
}
#endif
