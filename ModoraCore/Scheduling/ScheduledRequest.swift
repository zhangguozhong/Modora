import Foundation

@MainActor
package final class ScheduledRequest {
    /// 提交时锁定原生来源，宿主预写前重新验证。无来源请求不继承被覆盖页面的结果通道。
    package var nativeOrigin: (@MainActor () -> Bool)?
    package var explicitTarget = false
    package var receiver: UUID?
    package var sourceActivation: UUID?
    package var replaceTop = false
    /// 同一模块可多次入栈。等待鉴权期间不能重新选取另一条同类型记录。
    package var destinationID: UUID?
    package var returnOrigin: UUID?
    package var fallback: FallbackStamp?
    package var submittedAfterPop: UUID?
    package var isNavigation = false
    /// 异步审核恢复仍需在提交前再次检查离开条件。
    var checkedDeparture = false
    package var nativeReceipt: UUID?
    package func destination(_ manager: ModoraManager) -> NavigationHistory.Entry? {
        guard let destinationID else { return manager.history.last }
        return manager.history.entries.first { $0.token == destinationID }?.request
    }
    package let id = UUID()
    // 同一解析器共用一个可信来源集合，不保留原 URL 或任何外部参数。
    package var sourceGroup: UUID?
    package var external: Bool { sourceGroup != nil }
    package var depth = 0
    package var sequence: UInt64 = 0
    package var beforeExecution: (() -> Void)?
    package var target: ((any ModuleRoute), ModuleRouter?)?
    /// 已经预展示的宿主回执须与请求共享最终结果。先锁定 done，再允许回执重入。
    package var hostSettlement: (@MainActor (Bool) -> Void)?
    package var settled: ((Result<UUID, Error>) -> Void)?
    package enum Phase { case queue, review, suspension, execution, activation }
    private var phase: Phase = .queue
    private var since: TimeInterval?
    private var reviewed: TimeInterval = 0
    private var suspended: TimeInterval = 0
    private var executed: TimeInterval = 0
    /// 使用同一单调时钟进行区间切分。重定向或恢复只结束当前区间，不会重置累计值。
    private func transition(_ next: Phase, at now: TimeInterval) {
        let duration = max(0, now - (since ?? created))
        switch phase {
        case .queue: waited += duration
        case .review: reviewed += duration
        case .suspension: suspended += duration
        case .execution: executed += duration
        case .activation: deferred += duration
        }
        since = now
        phase = next
    }
    private var stageError: Error?
    /// 审核期间仍可取消。只换阶段预算，首次提交的总截止时间始终不变。
    package func waitForReview(_ seconds: TimeInterval?, phase: Phase = .queue, error: Error? = nil)
    {
        queued = true
        transition(phase, at: ProcessInfo.processInfo.systemUptime)
        deferredAt = nil
        stage = seconds.map(OperationDeadline.init)
        stageError = error
        schedule()
    }
    let total: OperationDeadline?
    var timings = RequestTimings()
    private var operationID: UUID?
    private let submittedFrom: UUID?
    private let generation: UUID
    private var stage: OperationDeadline?
    private var timer: Task<Void, Never>?
    private var created = ProcessInfo.processInfo.systemUptime
    private var deferredAt: TimeInterval?
    private var waited: TimeInterval = 0
    private var deferred: TimeInterval = 0
    private weak var manager: ModoraManager?
    private var source: OperationOrigin?
    private var queued = true
    package private(set) var done = false
    var independent: (@MainActor () -> Void)?
    var failure: Error?
    weak var transaction: OperationTransaction? {
        didSet { operationID = transaction?.operationID }
    }
    private var cancellation: OperationCancellation?
    private var completion: ((Result<UUID, Error>) -> Void)?
    private var page: (any PageCompletion)?
    package var hasEvents: Bool { page?.isSubscription == true }
    /// 发布后交互状态已移交窗口。等待导航器期间失败时，只撤销本次移交的对象。
    private weak var published: (any PageCompletion)?
    private var token: UUID?
    var detach: (() -> Void)?
    var pending: Bool { !done && deferredAt != nil }

    init(
        _ manager: ModoraManager,
        cancellation: OperationCancellation?,
        page: (any PageCompletion)?,
        completion: ((Result<UUID, Error>) -> Void)?
    ) {
        self.manager = manager
        submittedFrom = manager.presentation?.token
        generation = manager.contextGeneration
        self.cancellation = cancellation
        self.page = page
        self.completion = completion
        let timeout = manager.configuration.timeout
        total = timeout.total.map(OperationDeadline.init)
        stage = timeout.queueWait.map(OperationDeadline.init)
    }

    func arm(source: OperationOrigin?) {
        self.source = source
        source?.observe(id) { [weak self] in self?.cancel() }
        cancellation?.releaseQueued = { [weak self] in self?.reject(CancellationError()) }
        schedule()
    }

    /// 未设置预算时不创建定时任务。恢复前台不会重置首次提交的总截止点。
    private func schedule() {
        timer?.cancel()
        guard let limit = OperationDeadline.earliest(total, stage) else { return }
        timer = Task { @MainActor [weak self] in
            while limit.remaining > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(limit.remaining * 1e9)) } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            self?.expireIfNeeded()
        }
    }

    package func expireIfNeeded() {
        if total?.remaining == 0 {
            reject(RequestFailure.totalTimeout)
        } else if stage?.remaining == 0 {
            reject(
                stageError
                    ?? (pending ? RequestFailure.activationTimeout : RequestFailure.queueTimeout)
            )
        }
    }

    func start() -> Bool {
        expireIfNeeded()
        guard !done else { return false }
        if manager?.contextGeneration != generation || source?.revoked == true {
            reject(CancellationError())
            return false
        }
        let now = ProcessInfo.processInfo.systemUptime
        transition(.execution, at: now)
        beforeExecution?()
        beforeExecution = nil
        queued = false
        deferredAt = nil
        timer?.cancel()
        stage = nil
        stageError = nil
        cancellation?.releaseQueued = nil
        cancellation = nil
        detach = nil
        failure = nil
        return true
    }

    func deferUntilActive(in manager: ModoraManager) {
        guard !done else { return }
        let now = ProcessInfo.processInfo.systemUptime
        transition(.activation, at: now)
        deferredAt = now
        stage = manager.configuration.timeout.navigationDeferral.map(OperationDeadline.init)
        schedule()
    }

    func didPublish(_ token: UUID, in manager: ModoraManager) {
        guard !done, !pending else { return }
        self.token = token
        published = page
        manager.pageCompletion = page
        page = nil
    }

    func cancel(waitingActivation: UUID? = nil) {
        // 发布新页面会取消旧页的受管任务。等取消处理回到主线程时，页面可能已经提交，
        // 但窗口仍在后台等待宿主交付。此时回执和回调归新页所有，不应被旧任务撤销。
        // 必须在这里读取真实提交状态，不能用“当前页已变化”猜测是哪次请求完成了导航。
        if let waitingActivation, waitingActivation == sourceActivation,
            token != nil || transaction?.hasCommittedPresentation == true
        {
            return
        }
        // 已提交的页面不能回滚；等待宿主交付的观察者可以放弃等待。
        if manager?.awaitingDelivery === self {
            reject(CancellationError())
            return
        }
        guard token == nil, !done, transaction?.hasCommittedPresentation != true else { return }
        if queued || pending {
            reject(CancellationError())
        } else {
            failure = CancellationError()
            transaction?.cancel()
        }
    }

    func finish() {
        if manager?.awaitingDelivery === self {
            expireIfNeeded()
            transition(.execution, at: ProcessInfo.processInfo.systemUptime)
            deferredAt = nil
        }
        guard !pending, !done else { return }
        if let receipt = nativeReceipt, manager?.pendingNative == receipt,
            manager?.activation == receipt
        {
            reject(failure ?? RequestFailure.unavailable)
            return
        }
        if let token, let manager, manager.presentation?.token == token,
            manager.presentation?.generation == manager.contextGeneration
        {
            if manager.navigator != nil && manager.deliveredPresentationID != token {
                manager.awaitingDelivery = self
                stage = manager.configuration.timeout.navigationDeferral.map(OperationDeadline.init)
                let now = ProcessInfo.processInfo.systemUptime
                transition(.activation, at: now)
                deferredAt = now
                schedule()
                return
            }
            settle(.success(token))
        } else if let failure {
            reject(failure)
        } else if completion != nil {
            reject(RequestFailure.unavailable)
        } else {
            settle(.success(id))
        }
    }

    package func reject(_ error: Error) { settle(.failure(error)) }

    /// 必须先摘除等待者及负载，再交付结果。重置、来源撤销和计时器均可能在同一轮重入。
    private func settle(_ result: Result<UUID, Error>) {
        guard !done else { return }
        let end = ProcessInfo.processInfo.systemUptime
        transition(.execution, at: end)
        done = true
        // 首次终态就冻结测试订阅者。宿主确认、取消及完成回调都可能重入并创建记录器。
        // 宿主自己的回调仍在完成通知后读取，保持旧版交付次序。
        let delivery = manager?.testSink?.delivery()
        let confirm = hostSettlement
        hostSettlement = nil
        if case .success = result { confirm?(true) } else { confirm?(false) }
        if case .failure(let error) = result, let receipt = nativeReceipt, let manager,
            manager.activation == receipt, manager.pendingNative == receipt
        {
            manager.failedReceipt = NavigationFallbackContext(
                receipt: receipt,
                failure: error as? RequestFailure,
                cancelled: error is CancellationError
            )
            manager.scheduler.submit(.dismiss(receipt), to: manager)
        }
        if case .failure = result, let published, manager?.pageCompletion === published {
            manager?.pageCompletion = nil
            published.cancel()
        }
        settled?(result)
        settled = nil
        target = nil
        timer?.cancel()
        source?.observe(id, nil)
        source = nil
        detach?()
        detach = nil
        if manager?.awaitingDelivery === self { manager?.awaitingDelivery = nil }
        if manager?.pendingRequest === self {
            manager?.pendingRequest = nil
            manager?.pendingNavigation = nil
        }
        var error: Error?
        if case .failure(let cause) = result {
            error = cause
            cancellation?.releaseQueued = nil
            cancellation?.reject(cause)
            page?.cancel()
        }
        cancellation = nil
        page = nil
        let notify = completion
        completion = nil
        notify?(result)
        let observer = manager?.onRequestEvent
        if observer != nil || delivery != nil {
            let now = end
            let event = RequestEvent(
                id: id,
                operationID: operationID,
                sourcePresentationID: submittedFrom,
                destinationPresentationID: token ?? destinationID,
                isNavigationFallback: fallback != nil,
                succeeded: error == nil,
                timings: timings,
                reviewDuration: reviewed,
                suspensionDuration: suspended,
                executionDuration: executed,
                queueDuration: waited,
                activationDuration: deferred,
                elapsed: now - created,
                failure: error as? RequestFailure,
                cancelled: error is CancellationError
            )
            let epoch = generation
            Task { @MainActor [weak manager] in
                guard manager?.contextGeneration == epoch else { return }
                delivery?(event)
                observer?(event)
            }
        }
    }
}
