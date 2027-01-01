import Foundation

/// 标记业务回调派生的命令，允许跨窗口传递来源凭据。队列和子任务可以持有凭据，
/// 凭据不反向引用事务，避免一个延迟执行的任务把已退出页面一直保留。
@MainActor
package final class OperationOrigin {
    @TaskLocal
    package static var current: OperationOrigin?
    package weak var manager: ModoraManager?
    /// 实例凭据只持有布尔状态。旧任务可以留存凭据，不能借此保活模块或管理器。
    @MainActor
    package final class Instance {
        package init() {}
        var observers: [UUID: @MainActor () -> Void] = [:]
        var retired = false {
            didSet {
                guard retired else {
                    return
                }
                let pending = observers
                observers.removeAll()
                for cancel in pending.values {
                    cancel()
                }
            }
        }
    }
    private let instance: Instance?
    private let transaction: OperationOrigin?
    private let generation: UUID
    private var cancelled = false
    /// 只有尚未提交的跨窗口操作订阅撤销。监听者弱持有目标事务，不会保活另一窗口。
    private var listeners: [UUID: @MainActor () -> Void] = [:]
    package func observe(_ id: UUID, _ callback: (@MainActor () -> Void)?) {
        listeners[id] = callback
        transaction?.listeners[id] = callback
        // 已提交的来源仍可被独立卸载或跨登录重置，不能只监听事务回滚。
        instance?.observers[id] = callback
        manager?.outgoingRequests[id] = callback
    }
    var upstream: OperationOrigin?
    /// 截止时主执行器的计时任务可能仍未得到调度。业务写入也检查单调时钟。
    /// 校验成功后清空期限，允许正常派生任务沿用实例和会话凭据。
    package var expired: (() -> Bool)?
    package var revoked: Bool {
        cancelled || expired?() == true || manager?.contextGeneration != generation
            || instance?.retired == true
            || transaction?.revoked == true || upstream?.revoked == true
    }
    package func revoke() {
        guard !cancelled else {
            return
        }
        cancelled = true
        let callbacks = listeners
        listeners.removeAll()
        for callback in callbacks.values {
            callback()
        }
    }
    package init(
        _ manager: ModoraManager,
        instance: Instance? = nil,
        transaction: OperationOrigin? = nil
    ) {
        self.manager = manager
        self.generation = manager.contextGeneration
        self.instance = instance
        self.transaction = transaction
    }

    /// 区分候选页面的构造回调与用户从旧页面独立触发的操作。实例回调也携带事务根。
    package func belongs(to root: OperationOrigin) -> Bool { self === root || transaction === root }
    package static func source(in manager: ModoraManager) -> OperationOrigin? {
        // 系统通知接管按目标窗口独立记录候选者。普通业务命令应直接捕获 current。
        current?.manager === manager ? current : nil
    }
}

/// 一次打开、预热或事件唤醒独享一个事务。队列保证同一管理器一次只执行一个事务。
/// 服务容器使用写时复制，回滚恢复映射，不会撤销已提交对象内部的外部副作用。
@MainActor
package final class OperationTransaction {
    let activatingModuleID: ModuleDescriptor.ID
    package let intent: ActivationIntent
    package let generation: UUID

    // 固定槽位避免按字符串查找，也让不使用相应功能的操作跳过参与者分配。
    package var moduleParticipant: (any ModuleTransactionParticipant)?
    package var serviceParticipant: (any TransactionParticipant)?
    private var scopeParticipant: ScopeTransaction?
    package var hasPendingInstances: Bool {
        moduleParticipant?.hasPendingInstances == true
    }

    private var scope: ScopeTransaction {
        if let scopeParticipant {
            return scopeParticipant
        }
        let participant = ScopeTransaction()
        scopeParticipant = participant
        return participant
    }

    package var candidatePage: ResourceScope? {
        get {
            scopeParticipant?.candidate
        }
        set {
            scope.candidate = newValue
        }
    }

    /// 查询不创建作用域。写入时直接修改参与者的字典，嵌套工厂可复用同一键的结果。
    package var pageDelta: [ObjectIdentifier: Any] {
        get {
            scopeParticipant?.delta ?? [:]
        }
        _modify {
            yield &scope.delta
        }
    }

    package let origin: OperationOrigin
    package let deadline: OperationDeadline?
    package var cancellationReason: DiagnosticEvent.Reason?
    let started = ProcessInfo.processInfo.systemUptime
    let operationID = UUID()
    package var timings: RequestTimings?
    /// 未安装请求诊断时不为各阶段读取时钟。
    package var timingStart: TimeInterval? {
        timings == nil ? nil : ProcessInfo.processInfo.systemUptime
    }
    package func record(
        _ field: WritableKeyPath<RequestTimings, TimeInterval>,
        since start: TimeInterval?
    ) {
        if let start { timings?[keyPath: field] += ProcessInfo.processInfo.systemUptime - start }
    }
    var operationName = DiagnosticEvent.Operation.start
    var category = DiagnosticEvent.Category.module
    var routeType: Any.Type?
    var failure: (any Error)?
    var failedPhase: Phase?
    var upstream: OperationOrigin?
    /// 同步读取只能使用独立工厂，不能触发异步模块激活。
    package var synchronousServicesOnly = false
    /// 延迟服务可能有多个等待者，最后一个有效请求消失后禁止继续创建和提交。
    package var permitted: (() -> Bool)?
    /// 阶段描述资源归属。取消是独立信号，不能把已提交的事务改回可回滚阶段。
    package typealias Phase = DiagnosticEvent.Phase
    package private(set) var phase = Phase.preparing
    package func beginValidation() throws {
        guard phase == .preparing, !isCancelled else {
            throw CancellationError()
        }
        phase = .validating
    }
    /// 异步阶段仅借用一次取消入口，完成后立即解绑，不能误伤下一批任务。
    package var interrupt: (@MainActor () -> Void)?
    package var reportValidationFailure: (@MainActor () -> Void)?
    package var firstJobs: [@MainActor () async -> Void] = []
    package var renderingToken: UUID?
    package var pendingRedirects: [any ModuleRoute] = []
    package private(set) var isCancelled = false

    // 服务和模块共用解析路径，跨域循环必须先于待提交实例复用被发现。
    package var factoryPath: [Any.Type] = []

    /// 大部分请求只接触一个提供者，首个标识直接存储。更多依赖才分配集合。
    private var firstProvider: ObjectIdentifier?
    private var otherProviders: Set<ObjectIdentifier> = []
    package func touch(_ id: ObjectIdentifier) {
        if firstProvider == nil {
            firstProvider = id
        } else if firstProvider != id {
            otherProviders.insert(id)
        }
    }

    package convenience init(
        item: ModuleDescriptor,
        intent: ActivationIntent,
        manager: ModoraManager
    ) {
        self.init(root: item.id, intent: intent, manager: manager)
    }
    package init(root: ObjectIdentifier, intent: ActivationIntent, manager: ModoraManager) {
        deadline = OperationDeadline.earliest(
            manager.scheduler.running?.total,
            manager.configuration.timeout.operation.map(OperationDeadline.init)
        )
        origin = OperationOrigin(manager)
        if let deadline {
            origin.expired = {
                deadline.remaining == 0
            }
        }
        activatingModuleID = root
        self.intent = intent
        generation = manager.contextGeneration
    }

    /// 提交点后由导航器控制交付时机，不能再用准备阶段的快照回滚已提交页面。
    package var hasCommittedPresentation: Bool {
        guard case .present = intent else {
            return false
        }
        return phase == .committing || phase == .committed
    }
    package func cancel() {
        guard phase.canFinish, !isCancelled else {
            return
        }
        isCancelled = true
        if cancellationReason == nil {
            cancellationReason = .cancelled
        }
        origin.revoke()
        let stop = interrupt
        interrupt = nil
        stop?()
    }

    /// 在变更索引之前中断受卸载影响的事务，其他页面的准备可正常完成。
    func cancelIfAffected(
        by id: ModuleDescriptor.ID,
        policy: ModuleUnloadPolicy,
        graph: DependencyGraph
    ) {
        // 正式通知期间的卸载排在本次切换之后。登出或断窗仍直接调用 cancel 并更换代次。
        guard !hasCommittedPresentation else {
            return
        }
        if firstProvider == id || otherProviders.contains(id) || activatingModuleID == id
            || scopeParticipant?.candidate?.providers.contains(id) == true
            || moduleParticipant?.isAffected(by: id, policy: policy, graph: graph) == true
        {
            cancellationReason = .unloaded
            cancel()
        }
    }

    package func isCurrent(in manager: ModoraManager) -> Bool {
        !isCancelled && permitted?() != false && generation == manager.contextGeneration
            && manager.currentOperation === self
    }

    /// 截止检查可能同步触发 completion 和重入，检查之后再判断事务有效性。
    package func validate(in manager: ModoraManager) throws {
        if let id = intent.preparingEventID {
            guard manager.eventState?.checkDeadline(id) == true else {
                throw CancellationError()
            }
        }
        if upstream?.revoked == true {
            cancellationReason = .sourceRevoked
            cancel()
        }
        guard phase.canFinish, isCurrent(in: manager) else {
            throw CancellationError()
        }
    }

    /// 校验/准备任务自身先将超时转换为领域错误，其他同步阶段在提交前统一复核总预算。
    package func checkBudget() throws {
        if deadline?.remaining == 0 {
            cancellationReason = .timeout
            throw OperationFailure.timedOut
        }
    }

    /// 仅存在待创建实例时才进入模块包。纯路由和服务事务仍执行相同的取消与提交检查。
    package func prepare(in manager: ModoraManager) async throws {
        guard phase.canFinish, !isCancelled else {
            throw CancellationError()
        }
        guard let moduleParticipant, moduleParticipant.hasPendingInstances else {
            return
        }
        let start = timingStart
        defer { record(\.preparation, since: start) }
        try await moduleParticipant.prepare(self, in: manager)
    }

    /// 逻辑提交后只处理后续命令。共享服务直到当前操作确认成功才对其他窗口可见。
    package func commit(in manager: ModoraManager) {
        guard phase.canFinish, !isCancelled else {
            return
        }
        let start = timingStart
        defer { record(\.commit, since: start) }
        phase = .committing
        detachSource()
        origin.expired = nil
        scopeParticipant?.commit(in: manager)
        moduleParticipant?.commit(in: manager)
        serviceParticipant?.commit(in: manager)
        phase = .committed
    }

    /// 清理本次创建但未发布的实例，再按依赖顺序撤销已发布部分。旧页面及其服务保持原状。
    package func rollback(in manager: ModoraManager, error: (any Error)? = nil) {
        guard phase.canFinish else {
            return
        }
        failedPhase = phase
        failure = error
        let start = timingStart
        defer { record(\.rollback, since: start) }
        phase = .rollingBack
        detachSource()
        origin.revoke()
        scopeParticipant?.rollback(in: manager)
        if generation == manager.contextGeneration {
            manager.exitingToken = nil
        }
        moduleParticipant?.rollback(in: manager)
        serviceParticipant?.rollback(in: manager)
        phase = .rolledBack
    }
}
