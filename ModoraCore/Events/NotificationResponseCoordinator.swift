import Foundation

/// 进程回调和场景冷启动回调可能同时持有同一通知。请求 ID 允许复用，
/// 还须结合投递时间和用户动作，避免合并同一通知的不同操作。
struct ResponseIdentity: Hashable {
    let request: String
    let delivered: Date
    let action: String
}

@MainActor
final class NotificationResponseCoordinator {
    // 合并回调时保留每个候选窗口的代次及提交者。弱引用避免通知延长窗口寿命。
    private struct Candidate {
        weak var owner: ModoraManager?
        let generation: UUID
        let caller: EventExecution?
        let completion: (EventResult) -> Void
    }

    private final class Batch {
        var candidates = [Candidate]()
        var next = 0
        var started = false
    }
    private var pending: [ResponseIdentity: Batch] = [:]
    private var completed: [ResponseIdentity: EventResult] = [:]
    private var order = FIFOQueue<ResponseIdentity>()

    func deliver(
        _ identity: ResponseIdentity,
        event: SystemEvent,
        manager: ModoraManager,
        completion: @escaping (EventResult) -> Void
    ) {
        let caller = EventExecution.current
        guard caller?.valid != false else {
            completion(.cancelled)
            return
        }
        if let result = completed[identity] {
            completion(result)
            return
        }
        let candidate = Candidate(
            owner: manager,
            generation: manager.contextGeneration,
            caller: caller,
            completion: completion
        )
        if let existing = pending[identity] {
            existing.candidates.append(candidate)
            return
        }
        let batch = Batch()
        batch.candidates.append(candidate)
        pending[identity] = batch
        dispatch(batch, identity: identity, event: event)
    }

    /// 首个窗口在开始处理前断开时才移交。处理者一旦开始，即使被取消也不重复执行副作用。
    private func dispatch(_ batch: Batch, identity: ResponseIdentity, event: SystemEvent) {
        while batch.next < batch.candidates.count {
            let candidate = batch.candidates[batch.next]
            batch.next += 1
            guard let manager = candidate.owner, manager.contextGeneration == candidate.generation,
                candidate.caller?.valid != false,
                !manager.isDisconnected || manager.requestedSceneContext != nil
            else {
                continue
            }
            let capacity = manager.configuration.notificationHistoryLimit
            EventExecution.$current.withValue(candidate.caller) {
                _ = manager.submit(
                    event,
                    timeout: nil,
                    onStart: {
                        batch.started = true
                    }
                ) {
                    [self] result in
                    if result == .cancelled && !batch.started && batch.next < batch.candidates.count
                    {
                        dispatch(batch, identity: identity, event: event)
                    } else {
                        finish(identity, result: result, capacity: capacity)
                    }
                }
            }
            return
        }
        finish(identity, result: .cancelled, capacity: 0)
    }

    private func finish(_ identity: ResponseIdentity, result: EventResult, capacity: Int) {
        guard let batch = pending.removeValue(forKey: identity) else {
            return
        }
        if capacity > 0 && (result == .handled || result == .newData) {
            completed[identity] = result
            order.append(identity)
            while completed.count > capacity, let oldest = order.popFirst() {
                completed[oldest] = nil
            }
        }
        for candidate in batch.candidates {
            EventExecution.$current.withValue(candidate.caller) {
                candidate.completion(result)
            }
        }
    }
}
