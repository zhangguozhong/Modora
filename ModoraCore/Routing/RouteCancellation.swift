import Foundation

/// 取消回调可能不在主线程。锁只保护一个布尔值，不跨 await 或业务回调持有。
final class RouteCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    @MainActor
    private weak var target: ModuleActivationTransaction?

    @MainActor
    var onQueuedCancel: (() -> Void)?

    @MainActor
    func begin() -> Bool {
        guard onQueuedCancel != nil else {
            return false
        }
        onQueuedCancel = nil
        return true
    }

    // 每个请求有自己的弱事务引用。迟到的取消不能误伤队列中的下一次导航。
    @MainActor
    func attach(_ transaction: ModuleActivationTransaction) {
        target = transaction
        if isCancelled {
            transaction.cancel()
        }
    }

    var isCancelled: Bool {
        lock.lock()
        defer {
            lock.unlock()
        }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            let wake = self.onQueuedCancel
            self.onQueuedCancel = nil
            wake?()
            self.target?.cancel()
        }
    }
}
