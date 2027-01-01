import Foundation

/// 取消回调可能不在主线程。锁只保护一个布尔值，不跨 await 或业务回调持有。
package final class OperationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    @MainActor
    private weak var target: OperationTransaction?

    @MainActor
    package var onQueuedCancel: ((Error) -> Void)?
    @MainActor
    var releaseQueued: (() -> Void)?
    /// 唯一结算入口。先摘除命令负载，再唤醒调用者，避免迟到的取消干扰下一次执行。
    @MainActor
    func reject(_ error: Error) {
        let wake = onQueuedCancel
        onQueuedCancel = nil
        let release = releaseQueued
        releaseQueued = nil
        release?()
        wake?(error)
    }

    /// 如果请求还排在另一个窗口的慢任务后面，来源失效需要直接唤醒调用者。
    /// 已经开始的事务由执行器取消。这里仅处理排队阶段，避免在提交后更改已交付结果。
    @MainActor
    package func observeQueue(in manager: ModoraManager) -> (@MainActor () -> Void)? {
        guard let source = OperationOrigin.current, source.manager !== manager else {
            return nil
        }
        let token = UUID()
        source.observe(token) { [weak self] in
            guard let self, self.onQueuedCancel != nil else {
                return
            }
            self.cancel()
        }
        return {
            source.observe(token, nil)
        }
    }

    /// 等待者及事务仅由主执行器管理。取消入口仍允许从任意线程调用。
    @MainActor
    package init() {}

    @MainActor
    package func begin() -> Bool {
        guard onQueuedCancel != nil else {
            return false
        }
        onQueuedCancel = nil
        return true
    }

    // 每个请求有自己的弱事务引用。迟到的取消不能误伤队列中的下一次导航。
    @MainActor
    package func attach(_ transaction: OperationTransaction) {
        target = transaction
        if isCancelled {
            transaction.cancel()
        }
    }

    package var isCancelled: Bool {
        lock.lock()
        defer {
            lock.unlock()
        }
        return cancelled
    }

    package func cancel() {
        lock.lock()
        // 队列唤醒和在途打断共用一次信号，重复取消不再投递主执行器任务。
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        lock.unlock()
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            self.reject(CancellationError())
            self.target?.cancel()
        }
    }
}

/// 服务或页面可能是任意非 Sendable 对象。队列和调用方均在主执行器工作，
/// 通过受主执行器隔离的容器唤醒调用方，避免把对象本身当作跨线程消息发送。
@MainActor
package final class MainActorResult<Value> {
    package let value: Value

    package init(_ value: Value) {
        self.value = value
    }
}

/// 保留标准 continuation 的一次性恢复检查，只有返回到主执行器后才能取出真实业务值。
@MainActor
package func withMainActorResult<Value>(
    _ submit: (CheckedContinuation<MainActorResult<Value>, Error>) -> Void
) async throws -> Value {
    let result = try await withCheckedThrowingContinuation(submit)
    return result.value
}
