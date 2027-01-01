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
    init(_ manager: ModoraManager, _ transaction: OperationTransaction, timeout: TimeInterval) {
        deadline = OperationDeadline(timeout)
        nativeReceipt = manager.pendingNative
        confirmedPop = manager.lastConfirmedPop
        owner = transaction
        stamp = manager.contextGeneration
        activation = manager.activation
        history = manager.history.entries.map { $0.token }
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
        _ transaction: OperationTransaction,
        projected: [Any]? = nil,
        path: [UUID],
        policy: NavigationPolicy
    ) async throws {
        guard let host = navigator as? HostCheckpoint else { return }
        guard scheduler.running?.nativeOrigin?() != false else { throw RequestFailure.replaced }
        try transaction.validate(in: self)
        let timeout = min(host.hostTimeout, transaction.deadline?.remaining ?? host.hostTimeout)
        let pendingPresentation = PendingPresentation(self, transaction, timeout: timeout)
        pendingPresentation.projected = projected
        pendingPresentation.path = path
        // 原栈中的受保护页面仍可能通过返回菜单被跨过，提交前沿用更严格的一侧。
        pendingPresentation.controlsReturn =
            policy.backBehavior == .reviewFirst || requiresControlledBoundary
        guard pendingUI == nil else { throw RequestFailure.unavailable }
        pendingUI = pendingPresentation
        transaction.interrupt = { [weak pendingPresentation] in pendingPresentation?.abort() }
        defer { transaction.interrupt = nil }
        do {
            try await withCheckedThrowingContinuation {
                (waiter: CheckedContinuation<Void, Error>) in
                pendingPresentation.waiter = waiter
                scheduler.resumeIndependent(self)
                guard pendingPresentation.waiting else { return }
                pendingPresentation.work = Task { @MainActor in
                    do {
                        try Task.checkCancellation()
                        let finish = try await host.stage(page)
                        pendingPresentation.settle(.success(finish))
                    } catch { pendingPresentation.settle(.failure(error)) }
                }
                pendingPresentation.timer = Task { @MainActor in
                    do {
                        try await Task.sleep(
                            nanoseconds: UInt64(pendingPresentation.deadline.remaining * 1e9)
                        )
                    } catch { return }
                    pendingPresentation.work?.cancel()
                    pendingPresentation.settle(.failure(OperationFailure.timedOut))
                }
            }
        } catch {
            host.abandonStage()
            settlePresentation(transaction)
            throw error
        }
    }
    /// 只在发布调用栈退出时消费一次。先摘除记录，再通知允许重入的宿主。
    package func settlePresentation(_ transaction: OperationTransaction) {
        guard let pendingPresentation = pendingUI, pendingPresentation.owner === transaction else {
            return
        }
        pendingUI = nil
        let finish = pendingPresentation.finish
        pendingPresentation.finish = nil
        let published =
            transaction.hasCommittedPresentation && pendingPresentation.stamp == contextGeneration
            && pendingPresentation.target != nil
            && presentation?.token == pendingPresentation.target && !navigationHostClosed
        if published, let request = scheduler.running, !request.done {
            let activated = request.hostSettlement
            request.hostSettlement = { ok in
                finish?(ok)
                activated?(ok)
            }
        } else {
            finish?(published)
        }
    }
    /// 最后一次可重入的宿主检查仍在可撤销阶段。此后复核事务、窗口、访问和历史，
    /// 任何失败都由外层 defer 撤销，不能在这里提前交付成功回执。
    package func finishPresentation(_ transaction: OperationTransaction) throws {
        guard let pendingPresentation = pendingUI else {
            if navigator is HostCheckpoint { throw RequestFailure.replaced }
            return
        }
        guard pendingPresentation.owner === transaction, pendingPresentation.finish != nil,
            let host = navigator as? HostCheckpoint,
            host.canConfirm
        else { throw RequestFailure.replaced }
        try transaction.checkBudget()
        try transaction.validate(in: self)
        // 主执行器被同步宿主占用时，计时任务可能尚未执行，提交仍须服从原截止点。
        guard pendingPresentation.deadline.remaining > 0 else { throw OperationFailure.timedOut }
        // 宿主校验可以重入并确认原生返回。即便尚未切换激活周期，也不能再提交旧候选。
        guard pendingNative == pendingPresentation.nativeReceipt,
            lastConfirmedPop == pendingPresentation.confirmedPop,
            pendingUI === pendingPresentation, pendingPresentation.stamp == contextGeneration,
            pendingPresentation.activation == activation,
            pendingPresentation.history == history.entries.map({ $0.token }), !navigationHostClosed,
            navigator === host, transaction.isCurrent(in: self)
        else { throw RequestFailure.replaced }
    }
}
