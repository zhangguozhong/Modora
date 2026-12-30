import Foundation
import ModoraCore

/// 只处理回队和顺序，不在排序阶段创建事务。
extension RoutePolicy {
    /// 放行一个已批准的队首，直到其回到调度器或被取消才移动下一位。
    /// 等待排序的请求沿用队列预算，任何终态都必须推动后继，避免取消队首造成永久阻塞。
    func advance() {
        guard options.order == .submissionOrder, manager?.commandReview === self,
            let first = active.values.filter({ $0.ordered && $0.ticket == nil && !$0.deferred })
                .min(by: { $0.request.sequence < $1.request.sequence }),
            first.waitingTurn
        else { return }
        first.waitingTurn = false
        first.request.expireIfNeeded()
        guard !first.request.done else { return }
        first.send(first.command)
    }

    func emit(
        _ request: ScheduledRequest,
        _ state: RouteReviewEvent.State,
        failure: RouteReviewFailure? = nil
    ) {
        guard let observer = options.observe else { return }
        let event = RouteReviewEvent(
            id: request.id,
            state: state,
            failure: failure,
            origin: request.external ? .deepLink : .application
        )
        Task { @MainActor in observer(event) }
    }

    func enqueue(_ flow: RouteReview) {
        guard valid(flow) else {
            flow.request.reject(RouteAccessError.expired)
            return
        }
        flow.request.waitForReview(manager?.configuration.timeout.queueWait)
        if flow.approved && flow.ordered && options.order == .submissionOrder {
            flow.waitingTurn = true
            advance()
        } else {
            flow.send(flow.command)
        }
    }

}
