import Foundation

/// 只标记同一窗口中由业务回调衍生的命令。队列和子任务可以持有凭据，
/// 凭据不反向引用事务，避免一个延迟执行的任务把已退出页面一直保留。
@MainActor
package final class OperationOrigin {
    @TaskLocal
    package static var current: OperationOrigin?
    package weak var manager: ModoraManager?
    /// 实例凭据只持有布尔状态。旧任务可以留存凭据，不能借此保活模块或管理器。
    package final class Instance {
        package init() {}
        var retired = false
    }
    private let instance: Instance?
    private let transaction: OperationOrigin?
    private let generation: UUID
    private var cancelled = false
    package var revoked: Bool {
        cancelled || manager?.contextGeneration != generation || instance?.retired == true
            || transaction?.cancelled == true
    }
    package func revoke() {
        cancelled = true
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

    package static func source(in manager: ModoraManager) -> OperationOrigin? {
        guard current?.manager === manager else {
            return nil
        }
        return current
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
    /// 延迟服务可能有多个等待者，最后一个有效请求消失后禁止继续创建和提交。
    package var permitted: (() -> Bool)?
    private var finished = false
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
        origin = OperationOrigin(manager)
        activatingModuleID = root
        self.intent = intent
        generation = manager.contextGeneration
    }

    /// 提交点后由导航器控制交付时机，不能再用准备阶段的快照回滚已提交页面。
    package var hasCommittedPresentation = false
    /// 每笔事务至多一个进入校验。任务只保存实例及弱窗口凭据，完成或失败后立即摘除。
    package var entryValidationTask: Task<Void, Error>?
    package func cancel() {
        isCancelled = true
        entryValidationTask?.cancel()
        moduleParticipant?.cancel()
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
        guard isCurrent(in: manager) else {
            throw CancellationError()
        }
    }

    /// 仅存在待创建实例时才进入模块包。纯路由和服务事务仍执行相同的取消与提交检查。
    package func prepare(in manager: ModoraManager) async throws {
        guard let moduleParticipant, moduleParticipant.hasPendingInstances else {
            return
        }
        try await moduleParticipant.prepare(self, in: manager)
    }

    /// 逻辑提交后只处理后续命令。共享服务直到当前操作确认成功才对其他窗口可见。
    package func commit(in manager: ModoraManager) {
        guard !finished else {
            return
        }
        finished = true
        scopeParticipant?.commit(in: manager)
        moduleParticipant?.commit(in: manager)
        serviceParticipant?.commit(in: manager)
    }

    /// 清理本次创建但未发布的实例，再按依赖顺序撤销已发布部分。旧页面及其服务保持原状。
    package func rollback(in manager: ModoraManager) {
        guard !finished else {
            return
        }
        finished = true
        origin.revoke()
        scopeParticipant?.rollback(in: manager)
        if generation == manager.contextGeneration {
            manager.exitingToken = nil
        }
        moduleParticipant?.rollback(in: manager)
        serviceParticipant?.rollback(in: manager)
    }
}
