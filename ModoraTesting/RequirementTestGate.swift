import Foundation

/// 测试专用的可控条件。每个实例独立记录启动次数，支持先等待启动再触发完成，
/// 不依赖睡眠、轮询或 Router 类型。测试结束时可调用 cancel 解除全部等待。
@MainActor
public final class RequirementTestGate {
    public private(set) var attempts = 0
    public var pendingCount: Int { pending.count }
    private var pending: [UUID: CheckedContinuation<Bool, Error>] = [:]
    private var observers: [UUID: (Int, CheckedContinuation<Void, Error>)] = [:]
    public init() {}

    /// 模拟一个可取消的宿主任务。取消单个任务时只取走自己的 continuation。
    public func wait() async throws -> Bool {
        let id = UUID()
        return try await withTaskCancellationHandler(
            operation: {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    pending[id] = continuation
                    attempts += 1
                    for (key, waiter) in observers where waiter.0 <= attempts {
                        observers[key] = nil
                        waiter.1.resume()
                    }
                }
            },
            onCancel: {
                Task { @MainActor in
                    self.pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
                }
            }
        )
    }

    /// 等待累计第 count 次调用。先启动再订阅也不会漏掉信号。
    public func waitUntilStarted(_ count: Int = 1) async throws {
        let id = UUID()
        try await withTaskCancellationHandler(
            operation: {
                try Task.checkCancellation()
                if attempts >= count { return }
                try await withCheckedThrowingContinuation { continuation in
                    observers[id] = (count, continuation)
                }
            },
            onCancel: {
                Task { @MainActor in
                    self.observers.removeValue(forKey: id)?.1.resume(throwing: CancellationError())
                }
            }
        )
    }

    public func succeed() { finish(.success(true)) }
    public func deny() { finish(.success(false)) }
    public func fail(_ error: Error) { finish(.failure(error)) }
    public func cancel() {
        let waiting = observers
        observers.removeAll()
        for entry in waiting.values { entry.1.resume(throwing: CancellationError()) }
        fail(CancellationError())
    }
    private func finish(_ result: Result<Bool, Error>) {
        let listeners = pending
        pending.removeAll()
        for listener in listeners.values { listener.resume(with: result) }
    }
}
