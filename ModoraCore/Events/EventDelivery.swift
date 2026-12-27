import Foundation

/// 聚合策略只有一个入口。部分处理者超时不能覆盖其他处理者已取得的新数据。
struct EventResultAggregator {
    private(set) var value: EventResult = .unhandled
    private func priority(_ result: EventResult) -> Int {
        switch result {
        case .newData: return 6
        case .failed: return 5
        case .timedOut: return 4
        case .ambiguous: return 3
        case .cancelled: return 2
        case .handled: return 1
        case .unhandled: return 0
        }
    }

    mutating func insert(_ result: EventResult) {
        if priority(result) > priority(value) {
            value = result
        }
    }
}

/// 提交时用单调时钟确定截止点。即使主执行器繁忙，定时任务也不会重新获得整段预算。
struct EventDeadline {
    let end: TimeInterval
    init(_ seconds: TimeInterval) {
        let limit = Double(UInt64.max / 2) / 1e9
        end =
            Double(DispatchTime.now().uptimeNanoseconds) / 1e9
            + (seconds.isFinite ? min(max(0, seconds), limit) : 0)
    }
    var remaining: TimeInterval {
        max(0, end - Double(DispatchTime.now().uptimeNanoseconds) / 1e9)
    }
}

@MainActor
final class EventDelivery {
    let id = UUID()
    let generation: UUID
    let event: SystemEvent
    let deadline: EventDeadline
    private var remaining = Set<ObjectIdentifier>()
    private var jobs: [ObjectIdentifier: EventExecution] = [:]
    private var timer: Task<Void, Never>?
    private var completion: ((UUID, EventResult) -> Void)?
    private var results = EventResultAggregator()
    var active: Bool {
        completion != nil
    }

    init(
        _ event: SystemEvent,
        generation: UUID,
        timeout: TimeInterval,
        completion: @escaping (UUID, EventResult) -> Void
    ) {
        self.event = event
        self.generation = generation
        deadline = EventDeadline(timeout)
        self.completion = completion
    }

    func arm() {
        guard checkDeadline() else {
            return
        }
        // 持有请求直至完成，即使宿主提前释放管理器，也保留一次性系统回调。
        timer = Task { [self] in
            while active && deadline.remaining > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(deadline.remaining * 1e9))
                } catch {
                    return
                }
            }
            finish(.timedOut)
        }
    }

    func checkDeadline() -> Bool {
        if deadline.remaining <= 0 {
            finish(.timedOut)
        }
        return active
    }
    private weak var dispatcher: EventDispatcher?
    // 只有处理函数真正取得执行权才标记。准备期间取消仍可安全移交通知。
    var onStart: (() -> Void)?
    func bind(_ targets: [ModuleDescriptor], dispatcher: EventDispatcher) {
        self.dispatcher = dispatcher
        for item in targets where remaining.insert(item.id).inserted {
            dispatcher.beginDelivery(to: item.id)
        }
    }

    func contains(_ id: ObjectIdentifier) -> Bool {
        remaining.contains(id)
    }

    func run(_ owner: ObjectIdentifier, handler: any SystemEventHandling, pool: EventWorkPool) {
        let input = event, request = id
        let execution = EventExecution()
        jobs[owner] = execution
        pool.add(execution, for: owner, request: request)
        execution.task = Task { [weak self] in
            defer {
                pool.removeExecution(for: owner, requestID: request)
                execution.task = nil
            }
            guard execution.valid, self?.checkDeadline() == true else {
                return
            }
            self?.onStart?()
            self?.onStart = nil
            do {
                let result = try await EventExecution.$current.withValue(execution) {
                    try await handler.handleSystemEvent(input)
                }
                self?.resolve(owner, result)
            } catch {
                self?.resolve(owner, Task.isCancelled ? .cancelled : .failed)
            }
        }
    }

    func resolve(_ owner: ObjectIdentifier, _ result: EventResult) {
        guard remaining.contains(owner), checkDeadline() else {
            return
        }
        remaining.remove(owner)
        dispatcher?.endDelivery(to: owner)
        jobs.removeValue(forKey: owner)?.revoke(cancel: result == .cancelled)
        if remaining.isEmpty {
            finish(result)
        } else {
            results.insert(result)
        }
    }

    func finish(_ reason: EventResult) {
        guard let callback = completion else {
            return
        }
        completion = nil
        timer?.cancel()
        timer = nil
        // 截止、重置和主动取消只结算尚未返回的订阅者。
        for owner in remaining {
            dispatcher?.endDelivery(to: owner)
        }
        remaining.removeAll()
        onStart = nil
        for job in jobs.values {
            job.revoke(cancel: true)
        }
        jobs.removeAll()
        results.insert(reason)
        callback(id, results.value)
    }
}
