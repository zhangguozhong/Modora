#if canImport(UIKit)
import UIKit
import ModoraCore
import ModoraPresentation

extension ModoraManager {
    /// 宿主在选中栈发生变化时调用，页面仍使用原始 open。
    /// 推荐给已有导航事件的宿主。挂窗或选中标签页后绑定，原有改栈出口统一发送 changed。
    @discardableResult
    public func attach(
        _ navigationController: UINavigationController,
        observingHostEvents: Bool
    ) -> Bool {
        focus(
            navigationController,
            limit: configuration.maximumHistoryCount,
            automatic: !observingHostEvents
        )
    }
    func focus(_ n: UINavigationController, limit: Int, automatic: Bool) -> Bool {
        guard let w = n.viewIfLoaded?.window,
            VisibleController.locate(w)?.navigationController === n, limit > 0
        else { return false }
        guard let old = navigationAttachment else {
            guard initial(n), let l = navigationAttachment else { return false }
            l.limit = limit
            l.boundary.enabled = automatic
            return true
        }
        guard old.window === w, !old.pending, (old.active || presentationID == nil) else {
            return false
        }
        if old.nav === n, old.active {
            guard old.valid else { return false }
            if old.boundary.enabled != automatic {
                old.boundary.stop()
                old.boundary.enabled = automatic
                old.boundary.update(old)
            }
            old.suspended = false
            old.events.changed()
            return true
        }
        let existing = NavigationAttachment.owners.object(forKey: n)
        let l = existing ?? NavigationAttachment(w, n)
        guard existing == nil || (l.manager === self && l.valid && !l.pending) else { return false }
        if existing != nil {
            guard l.session.canInspect else { return false }
            l.audit()
            guard l.valid, l.manager === self, l.owns else { return false }
        }
        guard l.acceptsStack else { return false }
        guard select(l, nav: l.session, cleanup: { [weak old] in old?.cleanup() }) else {
            return false
        }
        if !old.active { evict(old) }
        l.suspended = false
        if existing == nil {
            l.limit = old.limit
            l.boundary.enabled = automatic
            l.bind(self)
        } else {
            l.audit()
        }
        return l.valid
    }
    @discardableResult
    /// 便捷模式在主循环即将休眠时核对受管栈，无需替换已有代理。
    public func attach(_ n: UINavigationController) -> Bool {
        focus(n, limit: configuration.maximumHistoryCount, automatic: true)
    }
    private func initial(_ n: UINavigationController) -> Bool {
        guard let w = n.viewIfLoaded?.window, w.windowScene != nil, w.rootViewController != nil,
            NavigationAttachment.owners.object(forKey: n) == nil
        else { return false }
        let l = NavigationAttachment(
            w,
            n,
            session: (navigator as? NavigationSession) ?? NavigationSession()
        )
        guard l.acceptsStack else { return false }
        guard install(l.session, holder: l) else { return false }
        l.bind(self)
        guard l.active, l.owns else {
            forget(l)
            return false
        }
        return true
    }
    var navigationAttachment: NavigationAttachment? { hostAttachment as? NavigationAttachment }
    /// 撤销本窗口全部受管栈。其他管理器的窗口不受影响。
    public func detach() async {
        releaseHidden()
        guard let l = navigationAttachment else { return }
        l.close()
        await waitUntilIdle()
        forget(l)
        // 仅在已挂窗、没有转场的旧宿主上完成本次同步移除的布局，避免立即重绑读到尚未挂载的根页。
        if let n = l.nav, n.transitionCoordinator == nil, n.viewIfLoaded?.window === l.window,
            l.window != nil, NavigationAttachment.owners.object(forKey: n) == nil
        {
            n.viewIfLoaded?.layoutIfNeeded()
        }
    }
}

/// 只读观察器自身不向主线程投递定时任务。活动期间每次即将休眠都会读栈，须计入成本。
@MainActor
final class StackObservation {
    private final class Token {
        var value: CFRunLoopObserver?
        deinit { if let value { CFRunLoopObserverInvalidate(value) } }
    }
    private let token = Token()
    var enabled = true
    private var lastMismatch: [ObjectIdentifier]?
    private var reading = false
    // 默认模式只在放行但尚未观察到返回结果时进行有限补查。无固定周期唤醒。
    private weak var departing: UIViewController?
    private var deadline: Task<Void, Never>?
    func watchPop(_ l: NavigationAttachment, _ top: UIViewController) {
        guard !enabled else { return }
        deadline?.cancel()
        departing = top
        let budget = l.manager?.configuration.timeout.navigationDeferral ?? l.transitionBudget
        guard budget.isFinite, budget > 0 else { return }
        deadline = Task { @MainActor [weak self, weak l] in
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(min(budget, l?.transitionBudget ?? budget) * 1e9)
                )
            } catch { return }
            guard let self, let l else { return }
            self.stop()
            l.events.changed()
        }
        update(l)
    }
    func update(_ l: NavigationAttachment) {
        guard enabled || deadline != nil, l.active, l.needsStackObservation else {
            stop()
            return
        }
        guard token.value == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(
            nil,
            CFRunLoopActivity.beforeWaiting.rawValue,
            true,
            Int.max
        ) { [weak self, weak l] _, _ in
            MainActor.assumeIsolated { if let l { self?.sample(l) } }
        }
        token.value = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, CFRunLoopMode.commonModes)
    }
    func stop() {
        deadline?.cancel()
        deadline = nil
        departing = nil
        if let value = token.value { CFRunLoopObserverInvalidate(value) }
        token.value = nil
        lastMismatch = nil
    }
    private func sample(_ l: NavigationAttachment) {
        guard l.active, l.needsStackObservation else {
            stop()
            return
        }
        guard !reading, !l.pending else { return }
        guard l.hasHost, let n = l.nav else {
            stop()
            l.events.changed()
            return
        }
        reading = true
        defer { reading = false }
        let stack = n.viewControllers
        if !enabled {
            if let departing, stack.contains(where: { $0 === departing }) { return }
            stop()
            l.events.changed()
            return
        }
        guard !stack.elementsEqual(l.expected, by: { ObjectIdentifier($0) == $1 }) else {
            lastMismatch = nil
            return
        }
        let ids = stack.map(ObjectIdentifier.init)
        guard ids != lastMismatch else { return }
        lastMismatch = ids
        l.events.changed()
    }
}
#endif
