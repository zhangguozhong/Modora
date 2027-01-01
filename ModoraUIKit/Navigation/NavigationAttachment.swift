#if canImport(UIKit)
import ModoraCore
import UIKit
import ModoraRouter
import ModoraPresentation

@MainActor
enum VisibleController {
    static func locate(_ w: UIWindow) -> UIViewController? {
        guard !w.isHidden, let root = w.rootViewController else { return nil }
        var current = root, seen = Set<ObjectIdentifier>()
        while seen.insert(ObjectIdentifier(current)).inserted {
            guard !current.isBeingDismissed, !current.isBeingPresented,
                current.transitionCoordinator == nil
            else { return nil }
            if let modal = current.presentedViewController {
                current = modal
                continue
            }
            if let tabs = current as? UITabBarController, let vc = tabs.selectedViewController {
                current = vc
                continue
            }
            if let nav = current as? UINavigationController, let vc = nav.visibleViewController {
                current = vc
                continue
            }
            if current is UISplitViewController || current is UIAlertController { return nil }
            guard current.viewIfLoaded?.window === w else { return nil }
            return current
        }
        return nil
    }
}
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
        guard valid, !suspended, !pending, let w = window, let n = nav else { return false }
        let matches = n.viewControllers.map(ObjectIdentifier.init) == expected
        if !matches { events.changed() }
        return matches && VisibleController.locate(w) === n.topViewController
    }
    let events = StackEvents()
    private func refreshPolicy() {
        guard !pending, valid, let m = manager, let n = nav,
            let top = n.topViewController, top === (m.currentPage as? VC)
        else { return }
        let safe =
            m.permitsBackMenu
            && (m.retainedPresentations.last.map {
                m.allowsNativeBack(to: $0.token, protectingContent: false)
            } ?? m.allowsNativeExit)
        top.navigationItem.hidesBackButton = !safe
        n.interactivePopGestureRecognizer?.isEnabled = safe && (gesture ?? true)
    }

    var prefix = [ObjectIdentifier]()
    func reconcile(_ n: UINavigationController) -> Bool {
        guard let key, let m = manager, let current = m.presentationID,
            let top = m.currentPage as? VC, n.topViewController === top
        else { return false }
        let pages = m.retainedPresentations.compactMap { $0.page as? VC } + [top]
        let base = m.retainedPresentations.map { $0.token } + [current]
        guard pages.count == base.count, expected == prefix + pages.map(ObjectIdentifier.init)
        else { return false }
        let physical = n.viewControllers.map(ObjectIdentifier.init)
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
        guard let n = nav, !n.viewControllers.isEmpty else { return false }
        return !n.viewControllers.contains(where: rejected.contains)
    }
    var needsStackObservation: Bool { !managed.isEmpty || rejected.anyObject != nil }
    var managed = Set<ObjectIdentifier>() { didSet { boundary.update(self) } }
    let session: NavigationSession
    let gesture: Bool?
    init(_ w: UIWindow, _ n: UINavigationController, session: NavigationSession? = nil) {
        self.session = session ?? NavigationSession()
        window = w
        // 弱集合与原导航控制器同寿命。离开该栈后，不再通过全局表跟踪撤销过的页面。
        rejected =
            (objc_getAssociatedObject(n, &Self.revokedKey) as? NSHashTable<UIViewController>)
            ?? NSHashTable<UIViewController>(options: [.weakMemory, .objectPointerPersonality])
        objc_setAssociatedObject(n, &Self.revokedKey, rejected, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        root = w.rootViewController
        scene = w.windowScene
        nav = n
        gesture = n.interactivePopGestureRecognizer?.isEnabled
        expected = n.viewControllers.map(ObjectIdentifier.init)
    }
    /// 显示层级与会话归属分开。切换 Tab 或临时全屏覆盖可能令视图离窗。
    var hasHost: Bool {
        guard owns, let manager, !manager.isDisconnected, active,
            connection.map(manager.isCurrentScene) ?? (manager.requestedSceneContext == nil),
            let window, let scene, window.windowScene === scene, !window.isHidden,
            let root, window.rootViewController === root, let n = nav
        else { return false }
        var cursor: UIViewController? = n
        while let current = cursor {
            if current === root { return true }
            cursor = current.parent ?? current.presentingViewController
        }
        return false
    }
    var valid: Bool { hasHost && nav?.viewIfLoaded?.window === window }
    func bind(_ m: ModoraManager) {
        guard let n = nav, Self.owners.object(forKey: n) == nil else {
            active = false
            return
        }
        prefix = n.viewControllers.map(ObjectIdentifier.init)
        manager = m
        connection = m.requestedSceneContext
        Self.owners.setObject(self, forKey: n)
        key = session.bind(m) { [weak self] frame in
            guard let self else { return }
            guard let frame else {
                self.cleanup()
                return
            }
            self.refreshPolicy()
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
            guard let self, self.valid, !self.suspended, let w = self.window, let n = self.nav
            else { return false }
            return n.viewControllers.map(ObjectIdentifier.init) == self.staged
                && VisibleController.locate(w) === n.topViewController
        }
        session.hostProof = { [weak self] in self?.proof == true }
        session.prepareHost = { [weak self] value in
            guard let self, let page = value as? VC else { throw CancellationError() }
            return try await self.stage(page)
        }
        session.checkpoint = { [weak self] in self?.audit() }
        events.install(self)
        session.sync()
    }
    /// 按实例身份核对受管连续区段。隐藏栈只能裁剪自己的历史，不能结算前台栈请求。
    func audit() {
        if active, !pending, owns, let n = nav, n.transitionCoordinator == nil {
            let stack = n.viewControllers
            if !stack.isEmpty && managed.isEmpty && !stack.contains(where: rejected.contains) {
                prefix = stack.map(ObjectIdentifier.init)
                expected = prefix
            }
            let keep = stack.filter { !rejected.contains($0) }
            if keep.count != stack.count && !keep.isEmpty {
                n.setViewControllers(keep, animated: false)
                if n.viewControllers.elementsEqual(keep, by: { $0 === $1 }) {
                    events.changed()
                    return
                }
                close()
                return
            }
        }
        if let m = manager, m.navigationAttachment !== self {
            guard hasHost, let n = nav else {
                m.evict(self)
                return
            }
            let ids = n.viewControllers.map(ObjectIdentifier.init)
            if ids != expected && !ids.starts(with: expected) {
                if ids.starts(with: prefix),
                    m.trimHidden(self, keeping: Array(ids.dropFirst(prefix.count)))
                {
                    expected = ids
                    managed.formIntersection(ids)
                } else {
                    m.evict(self)
                }
            }
            return
        }
        guard active, !pending, nav?.transitionCoordinator == nil else { return }
        guard hasHost, let n = nav else {
            close()
            return
        }
        refreshPolicy()
        let physical = n.viewControllers.map(ObjectIdentifier.init)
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
            expected.starts(with: physical), let m = manager,
            let entry = m.retainedPresentations.first(where: {
                ($0.page as? VC) === n.topViewController
            }),
            let receipt = m.navigationReceipt,
            m.allowsNativeBack(to: entry.token, protectingContent: false)
        {
            expected = physical
            managed.formIntersection(physical)
            // 系统已改变物理栈，立即撤销原顶页。复核失败时由原生回执失败路径清理。
            m.confirmNavigationDismissal(receipt, returningTo: entry.token)
            return
        }

        if physical != expected && !reconcile(n), let key {
            session.externalExit(key)
        }
    }
    func cleanup() {
        boundary.stop()
        events.stop()
        active = false
        guard owns, let n = nav else { return }
        defer { if !pending { Self.owners.removeObject(forKey: n) } }
        if !pending {
            // 即使宿主吞写或稍后重放，已退役实例也不再属于可接管的原生前缀。
            let stack = n.viewControllers
            for page in stack where managed.contains(ObjectIdentifier(page)) { rejected.add(page) }
            let keep = stack.filter { !rejected.contains($0) }
            if !keep.isEmpty && keep.count != stack.count {
                n.setViewControllers(keep, animated: false)
            }
        }
        if let gesture { n.interactivePopGestureRecognizer?.isEnabled = gesture }
    }
    func close() {
        if let m = manager, m.navigationAttachment !== self {
            m.evict(self)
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
    private func waitForDisplayFrame(w: UIWindow?) async throws {
        guard let rate = w?.windowScene?.screen.maximumFramesPerSecond, rate > 0 else {
            throw CancellationError()
        }
        try await Task.sleep(nanoseconds: NSEC_PER_SEC / UInt64(rate))
    }
    /// 直接推入真实控制器。失败时只有物理栈仍完全等于候选快照才能还原，避免覆盖宿主的新页面。
    func stage(_ page: VC) async throws -> @MainActor (Bool) -> Void {
        // 刚移交宿主时，前缀已恢复，但 UIKit 可能尚未把根页挂回窗口。
        let start = ProcessInfo.processInfo.systemUptime
        while valid, let n = nav, n.topViewController?.viewIfLoaded?.window == nil,
            n.viewControllers.map(ObjectIdentifier.init) == expected,
            ProcessInfo.processInfo.systemUptime - start < transitionBudget
        {
            try await waitForDisplayFrame(w: window)
        }
        if managed.isEmpty, let n = nav, !pending, valid {
            guard !n.viewControllers.contains(where: { rejected.contains($0) }) else {
                throw CancellationError()
            }
            expected = n.viewControllers.map(ObjectIdentifier.init)
            prefix = expected
        }
        guard valid, !suspended, !pending, let n = nav, let w = window,
            VisibleController.locate(w) === n.topViewController,
            n.viewControllers.map(ObjectIdentifier.init) == expected
        else { throw CancellationError() }
        let prior = n.viewControllers, old = managed
        let restoring = prior.firstIndex(where: { $0 === page })
        guard let m = manager, m.navigationAttachment === self else { throw CancellationError() }
        let target: [UIViewController]
        if let restoring {
            guard m.pendingPages == nil,
                m.retainedPresentations.contains(where: { ($0.page as? VC) === page })
            else { throw CancellationError() }
            target = Array(prior[...restoring])
        } else {
            guard let projection = m.pendingPages as? [UIViewController], projection.last === page,
                page.parent == nil, page.presentingViewController == nil, !rejected.contains(page),
                projection.count <= m.laneDepth + 1,
                m.occupancy - managed.count + projection.count <= limit,
                Set(projection.map(ObjectIdentifier.init)).count == projection.count,
                !prior.contains(where: { $0 === page })
            else { throw CancellationError() }
            target = Array(prior.prefix(prefix.count)) + projection
        }
        let ids = target.map(ObjectIdentifier.init)
        guard Set(ids).count == ids.count else { throw CancellationError() }
        let appendOnly =
            target.count == prior.count + 1
            && target.dropLast().elementsEqual(prior, by: { $0 === $1 })
        let op = UUID()
        staged = ids
        operation = op
        pending = true
        rejected.remove(page)
        managed.insert(ObjectIdentifier(page))
        // 在原生 push 之前封住手势与系统返回按钮。viewWillAppear 同步执行时，
        // 不能依赖转场结束后才到达的 didShow。失败只归还本次操作修改的设置。
        // 允许离开与允许预览是两条独立约束。当前页在追加后才成为历史，
        // 预提交阶段的 permitsBackMenu 尚未包含它，必须在此单独校验。
        let controlled =
            session.preparingControlledReturn || !m.permitsBackMenu
            || (appendOnly && m.visibleIsProtected)
        let oldHidden = page.navigationItem.hidesBackButton
        let oldGesture = n.interactivePopGestureRecognizer?.isEnabled
        if controlled {
            page.navigationItem.hidesBackButton = true
            n.interactivePopGestureRecognizer?.isEnabled = false
        }
        if restoring == nil && appendOnly {
            n.pushViewController(page, animated: animate)
            if animate { n.view.layoutIfNeeded() }
        } else {
            n.setViewControllers(target, animated: false)
        }
        var cancelled = false
        n.transitionCoordinator?.animate(alongsideTransition: nil) { ctx in
            cancelled = ctx.isCancelled
        }
        // 以转场结束和实际挂载为准。只在本次操作预算内等待布局，不建立常驻定时器。
        let deadline = start + transitionBudget
        while (n.transitionCoordinator != nil || (valid && page.viewIfLoaded?.window !== w))
            && ProcessInfo.processInfo.systemUptime < deadline && !Task.isCancelled
        {
            try? await waitForDisplayFrame(w: w)
        }
        let finish: @MainActor (Bool) -> Void = { [weak self] ok in
            guard let self, self.operation == op, self.owns else { return }
            self.staged = nil
            self.operation = nil
            self.pending = false
            defer { self.events.changed() }
            if ok {

                self.expected = ids
                self.managed.formIntersection(ids)
                self.refreshPolicy()
                return
            }
            if controlled {
                page.navigationItem.hidesBackButton = oldHidden
                if let oldGesture { n.interactivePopGestureRecognizer?.isEnabled = oldGesture }
            }
            if restoring == nil {
                self.rejected.add(page)
                self.managed = old
            }
            if self.owns && n.transitionCoordinator == nil
                && n.viewControllers.map(ObjectIdentifier.init) == ids
            {
                n.setViewControllers(prior, animated: false)
                self.managed = old
            }
            if !self.active {
                self.cleanup()
                if self.closing, let key = self.key {
                    self.closing = false
                    self.session.close(key)
                }
            } else if !self.valid {
                self.close()
            } else {
                self.audit()
            }
        }
        guard valid, !suspended, !Task.isCancelled, !cancelled, n.transitionCoordinator == nil,
            n.viewControllers.map(ObjectIdentifier.init) == ids, page.viewIfLoaded?.window === w,
            n.topViewController === page
        else {
            finish(false)
            throw CancellationError()
        }
        return finish
    }
}
#endif
