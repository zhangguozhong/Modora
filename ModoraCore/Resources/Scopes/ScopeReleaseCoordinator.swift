import Foundation

/// ARC 可能在任意线程析构。锁只保护待释放标识，不在锁内调度、清理 UI 或运行用户代码。
/// 由首个标识唤醒窗口，整批共享一条命令和一次模块回收，避免逐个扫描依赖图。
package final class ScopeReleaseCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Set<UUID>()
    @MainActor
    private weak var manager: ModoraManager?
    @MainActor
    private var scheduled = false

    @MainActor
    package init(manager: ModoraManager) {
        self.manager = manager
    }

    var hasPending: Bool {
        lock.lock()
        defer {
            lock.unlock()
        }
        return !pending.isEmpty
    }

    package func submit(_ id: UUID) {
        lock.lock()
        let wake = pending.isEmpty
        pending.insert(id)
        lock.unlock()
        if wake {
            Task { @MainActor [weak self] in
                self?.scheduleIfNeeded()
            }
        }
    }

    private func take() -> Set<UUID> {
        lock.lock()
        defer {
            lock.unlock()
        }
        let batch = pending
        pending = []
        return batch
    }

    @MainActor
    func scheduleIfNeeded() {
        guard !scheduled, hasPending, let manager else {
            return
        }
        scheduled = true
        if manager.pendingUI?.waiting == true {
            OperationOrigin.$current.withValue(nil) { manager.finishResolvedScopes(drain()) }
        } else {
            manager.scheduler.submit(.releaseScopes, to: manager)
        }
    }

    /// 先允许下一批入队，再交出当前集合。清理回调中发生的析构不会被遗漏。
    @MainActor
    func drain() -> Set<UUID> {
        scheduled = false
        return take()
    }
}
