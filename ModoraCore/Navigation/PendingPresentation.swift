import Foundation

/// 一个窗口只允许一个待确认操作。迟到的确认不能替另一次访问交付资源。
@MainActor
package final class PendingPresentation {
    typealias Finish = @MainActor (Bool) -> Void
    package weak var owner: OperationTransaction?
    let stamp: UUID
    let history: [UUID]
    let activation: UUID
    let nativeReceipt: UUID?
    let confirmedPop: UUID?
    let deadline: OperationDeadline
    // 页面尚未交付时只向适配器提供返回约束，不提前授予页面业务操作权限。
    package var controlsReturn = false
    var projected: [Any]?
    package var path: [UUID] = []
    var target: UUID? { path.last }
    var finish: Finish?
    var waiter: CheckedContinuation<Void, Error>?
    var work: Task<Void, Never>?
    var timer: Task<Void, Never>?
    package var waiting: Bool { waiter != nil }
    init(_ m: ModoraManager, _ t: OperationTransaction, timeout: TimeInterval) {
        deadline = OperationDeadline(timeout)
        nativeReceipt = m.pendingNative
        confirmedPop = m.lastConfirmedPop
        owner = t
        stamp = m.contextGeneration
        activation = m.activation
        history = m.history.entries.map { $0.token }
    }
    func settle(_ outcome: Result<Finish, Error>) {
        guard let w = waiter else {
            if case .success(let cleanup) = outcome { cleanup(false) }
            return
        }
        waiter = nil
        timer?.cancel()
        timer = nil
        work = nil
        switch outcome {
        case .success(let f):
            finish = f
            w.resume()
        case .failure(let error): w.resume(throwing: error)
        }
    }
    package func abort() {
        work?.cancel()
        settle(.failure(CancellationError()))
    }
}
extension ModoraManager {
    package var pendingPages: [Any]? { pendingUI?.projected }
    package var permitsBackMenu: Bool {
        !requiresControlledBoundary
            && retainedEntries.allSatisfy {
                $0.view.navigationPolicy.contentProtection == .standard
            }
    }
    package var visibleIsProtected: Bool {
        presentation?.navigationPolicy.contentProtection == .protected
    }
    /// 先登记等待者再启动宿主。取消、超时与正常完成争用同一个续体，迟到的宿主只允许撤销自己的候选页。
    package func awaitHost(
        _ page: Any,
        _ t: OperationTransaction,
        projected: [Any]? = nil,
        path: [UUID],
        policy: NavigationPolicy
    ) async throws {
        guard let host = navigator as? HostCheckpoint else { return }
        try t.validate(in: self)
        let timeout = min(host.hostTimeout, t.deadline?.remaining ?? host.hostTimeout)
        let p = PendingPresentation(self, t, timeout: timeout)
        p.projected = projected
        p.path = path
        // 原栈中的受保护页面仍可能通过返回菜单被跨过，提交前沿用更严格的一侧。
        p.controlsReturn = policy.backBehavior == .reviewFirst || requiresControlledBoundary
        guard pendingUI == nil else { throw RequestFailure.unavailable }
        pendingUI = p
        t.interrupt = { [weak p] in p?.abort() }
        defer { t.interrupt = nil }
        do {
            try await withCheckedThrowingContinuation {
                (waiter: CheckedContinuation<Void, Error>) in
                p.waiter = waiter
                scheduler.resumeIndependent(self)
                guard p.waiting else { return }
                p.work = Task { @MainActor in
                    do {
                        try Task.checkCancellation()
                        let finish = try await host.stage(page)
                        p.settle(.success(finish))
                    } catch { p.settle(.failure(error)) }
                }
                p.timer = Task { @MainActor in
                    do {
                        try await Task.sleep(nanoseconds: UInt64(p.deadline.remaining * 1e9))
                    } catch { return }
                    p.work?.cancel()
                    p.settle(.failure(OperationFailure.timedOut))
                }
            }
        } catch {
            host.abandonStage()
            settlePresentation(t)
            throw error
        }
    }
    /// 只在发布调用栈退出时消费一次。先摘除记录，再通知允许重入的宿主。
    package func settlePresentation(_ t: OperationTransaction) {
        guard let p = pendingUI, p.owner === t else { return }
        pendingUI = nil
        let finish = p.finish
        p.finish = nil
        let published =
            t.hasCommittedPresentation && p.stamp == contextGeneration && p.target != nil
            && presentation?.token == p.target && !navigationHostClosed
        if published, let r = scheduler.running, !r.done {
            let activated = r.hostSettlement
            r.hostSettlement = { ok in
                finish?(ok)
                activated?(ok)
            }
        } else {
            finish?(published)
        }
    }
    /// 最后一次可重入的宿主检查仍在可撤销阶段。此后复核事务、窗口、访问和历史，
    /// 任何失败都由外层 defer 撤销，不能在这里提前交付成功回执。
    package func finishPresentation(_ t: OperationTransaction) throws {
        guard let p = pendingUI else {
            if navigator is HostCheckpoint { throw RequestFailure.replaced }
            return
        }
        guard p.owner === t, p.finish != nil, let host = navigator as? HostCheckpoint,
            host.canConfirm
        else { throw RequestFailure.replaced }
        try t.checkBudget()
        try t.validate(in: self)
        // 主执行器被同步宿主占用时，计时任务可能尚未执行，提交仍须服从原截止点。
        guard p.deadline.remaining > 0 else { throw OperationFailure.timedOut }
        // 宿主校验可以重入并确认原生返回。即便尚未切换激活周期，也不能再提交旧候选。
        guard pendingNative == p.nativeReceipt, lastConfirmedPop == p.confirmedPop,
            pendingUI === p, p.stamp == contextGeneration, p.activation == activation,
            p.history == history.entries.map({ $0.token }), !navigationHostClosed,
            navigator === host, t.isCurrent(in: self)
        else { throw RequestFailure.replaced }
    }
}
