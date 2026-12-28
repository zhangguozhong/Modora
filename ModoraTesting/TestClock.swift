import Foundation

/// 供测试替身显式注入的虚拟时钟。推进时间只影响本实例的等待者，不篡改系统时钟。
@MainActor
public final class TestClock {
    private struct Alarm {
        let deadline: TimeInterval
        let continuation: CheckedContinuation<Void, Error>
    }
    private var alarms: [UUID: Alarm] = [:]
    public private(set) var now: TimeInterval = 0
    public var pendingCount: Int { alarms.count }
    public init() {}

    public func sleep(for seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        guard seconds.isFinite, seconds > 0 else { return }
        let id = UUID()
        try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation { continuation in
                    alarms[id] = Alarm(deadline: now + seconds, continuation: continuation)
                }
            },
            onCancel: {
                Task { @MainActor [weak self] in
                    self?.alarms.removeValue(forKey: id)?.continuation.resume(
                        throwing: CancellationError()
                    )
                }
            }
        )
    }

    public func advance(by seconds: TimeInterval) {
        precondition(seconds >= 0 && (now + seconds).isFinite)
        now += seconds
        for (id, alarm) in alarms where alarm.deadline <= now {
            alarms.removeValue(forKey: id)?.continuation.resume()
        }
    }
}
