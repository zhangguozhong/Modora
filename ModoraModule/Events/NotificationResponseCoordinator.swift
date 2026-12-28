import ModoraCore
import Foundation

/// 进程回调和场景冷启动回调可能同时持有同一通知。请求 ID 允许复用，
/// 还须结合投递时间和用户动作，避免合并同一通知的不同操作。
package struct ResponseIdentity: Hashable {
    package let request: String
    package let delivered: Date
    package let action: String
}

@MainActor
package final class NotificationResponseCoordinator {
    // 合并回调时保留每个候选窗口的代次及提交者。弱引用避免通知延长窗口寿命。
    private struct Candidate {
        weak var owner: ModoraManager?
        let generation: UUID
        let caller: EventExecution?
        let source: OperationOrigin?
        // 即使由另一窗口完成合并请求，也要恢复这一位调用者自己的提交环境。
        @MainActor
        func withOrigin(_ body: () -> Void) {
            let scene = owner.map {
                SceneOrigin($0, generation: generation)
            }
            SceneOrigin.$current.withValue(scene) {
                OperationOrigin.$current.withValue(source) {
                    EventExecution.$current.withValue(caller, operation: body)
                }
            }
        }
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

    package func deliver(
        _ identity: ResponseIdentity,
        event: SystemEvent,
        manager: ModoraManager,
        completion: @escaping (EventResult) -> Void
    ) {
        let caller = EventExecution.current
        guard manager.acceptsInput else {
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
            source: OperationOrigin.source(in: manager),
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
                candidate.caller?.valid != false, candidate.source?.revoked != true,
                !manager.isDisconnected || manager.requestedSceneContext != nil
            else {
                continue
            }
            let capacity = manager.configuration.notificationHistoryLimit
            candidate.withOrigin {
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
            candidate.withOrigin {
                candidate.completion(result)
            }
        }
    }
}

extension ApplicationContext {
    /// 通知去重范围覆盖同一应用的所有窗口，未接入模块分发时不分配历史表。
    var responses: NotificationResponseCoordinator {
        if let existing = responseCoordinator as? NotificationResponseCoordinator {
            return existing
        }
        let coordinator = NotificationResponseCoordinator()
        responseCoordinator = coordinator
        return coordinator
    }
}
