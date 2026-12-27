import ModoraCore
import Foundation

/// 每个容器只安排一次最近的唤醒。再次成为依赖或活动页面时，移除原截止时间。
@MainActor
final class IdleReclamationTimer {
    private var task: Task<Void, Never>?
    private var deadlines: [ModuleDescriptor.ID: TimeInterval] = [:]
    private var next: TimeInterval?

    var needsUpdate: Bool {
        next != nil || !deadlines.isEmpty
    }

    func expired(_ id: ModuleDescriptor.ID, after seconds: TimeInterval, now: TimeInterval) -> Bool
    {
        guard seconds.isFinite && seconds >= 0 else {
            return false
        }
        if deadlines[id] == nil {
            deadlines[id] = now + seconds
        }
        return (deadlines[id] ?? .infinity) <= now
    }

    func forget(_ id: ModuleDescriptor.ID) {
        deadlines[id] = nil
    }

    func schedule(after evaluatedAt: TimeInterval, _ wake: @escaping @MainActor () -> Void) {
        // 已到期但仍被环中其他模块保留的截止点不重复唤醒，等下一个有效截止点再统一判定。
        let earliest = deadlines.values.lazy.filter {
            $0 > evaluatedAt
        }.min()
        guard earliest != next else {
            return
        }
        task?.cancel()
        next = earliest
        guard let earliest else {
            task = nil
            return
        }
        let remaining = max(0, earliest - ProcessInfo.processInfo.systemUptime)
        // 将秒换算为纳秒前限制上界，避免超长等待导致整数转换溢出。
        let limit = Double(UInt64.max / 2) / 1e9
        let interval = UInt64(min(remaining, limit) * 1e9)
        task = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: interval)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else {
                return
            }
            self.next = nil
            wake()
        }
    }

    deinit {
        task?.cancel()
    }
}
