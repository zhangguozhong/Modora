#if canImport(UIKit)
import UIKit
import ModoraCore

/// 只读观察器自身不向主线程投递定时任务。活动期间每次即将休眠都会读栈，须计入成本。
@MainActor
final class StackObservation {
    private final class Token {
        var value: CFRunLoopObserver?
        deinit { if let value { CFRunLoopObserverInvalidate(value) } }
    }
    private let token = Token()
    private(set) var synchronization: NavigationSynchronization = .automatic
    private var enabled: Bool { synchronization == .automatic }

    /// 旧模式遗留的补查任务不能跨越策略切换。重复接入同一模式时保留进行中的确认。
    func apply(_ mode: NavigationSynchronization, to attachment: NavigationAttachment) {
        guard synchronization != mode else { return }
        stop()
        synchronization = mode
        update(attachment)
    }
    private var lastMismatch: [ObjectIdentifier]?
    private var reading = false
    // 默认模式只在放行但尚未观察到返回结果时进行有限补查。无固定周期唤醒。
    private weak var departing: UIViewController?
    private var deadline: Task<Void, Never>?
    func watchPop(_ attachment: NavigationAttachment, _ top: UIViewController) {
        guard !enabled else { return }
        deadline?.cancel()
        departing = top
        let budget =
            attachment.manager?.configuration.timeout.navigationDeferral
            ?? attachment.transitionBudget
        guard budget.isFinite, budget > 0 else { return }
        deadline = Task { @MainActor [weak self, weak attachment] in
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(min(budget, attachment?.transitionBudget ?? budget) * 1e9)
                )
            } catch { return }
            guard let self, let attachment else { return }
            self.stop()
            attachment.events.changed()
        }
        update(attachment)
    }
    func update(_ attachment: NavigationAttachment) {
        guard enabled || deadline != nil, attachment.active, attachment.needsStackObservation else {
            stop()
            return
        }
        guard token.value == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(
            nil,
            CFRunLoopActivity.beforeWaiting.rawValue,
            true,
            Int.max
        ) { [weak self, weak attachment] _, _ in
            MainActor.assumeIsolated { if let attachment { self?.sample(attachment) } }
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
    private func sample(_ attachment: NavigationAttachment) {
        guard attachment.active, attachment.needsStackObservation else {
            stop()
            return
        }
        guard !reading, !attachment.pending else { return }
        guard attachment.hasHost, let navigationController = attachment.nav else {
            stop()
            attachment.events.changed()
            return
        }
        reading = true
        defer { reading = false }
        let stack = navigationController.viewControllers
        if !enabled {
            if let departing, stack.contains(where: { $0 === departing }) { return }
            stop()
            attachment.events.changed()
            return
        }
        guard !stack.elementsEqual(attachment.expected, by: { ObjectIdentifier($0) == $1 }) else {
            lastMismatch = nil
            return
        }
        let ids = stack.map(ObjectIdentifier.init)
        guard ids != lastMismatch else { return }
        lastMismatch = ids
        attachment.events.changed()
    }
}
#endif
