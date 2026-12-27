/// 事务统一决定何时结束，各参与者只负责自己的变更。按职责固定调用顺序，
/// 即使服务工厂先触发模块构造，回滚时也必须等模块清理后才能还原服务缓存。
/// 管理器和事务由调用方临时传入，参与者无需保存指向它们的强引用。
@MainActor
package protocol TransactionParticipant: AnyObject {
    func commit(in manager: ModoraManager)
    func rollback(in manager: ModoraManager)
}

extension TransactionParticipant {
    /// 已在准备阶段完成发布的参与者只需要补偿失败路径。
    package func commit(in manager: ModoraManager) {}
}

/// 只有模块需要异步准备和依赖图判定。Core 不持有模块计划，也无须链接模块实现。
@MainActor
package protocol ModuleTransactionParticipant: TransactionParticipant {
    var hasPendingInstances: Bool {
        get
    }
    func prepare(_ transaction: OperationTransaction, in manager: ModoraManager) async throws
    func cancel()
    func isAffected(
        by id: ModuleDescriptor.ID,
        policy: ModuleUnloadPolicy,
        graph: DependencyGraph
    ) -> Bool
}

/// 候选页面成功时由导航或外部绑定接管，失败时由事务释放。
/// 已发布的页面只能暂存新增的工厂结果，延迟解析在复核页面身份后才合并这份增量。
@MainActor
final class ScopeTransaction: TransactionParticipant {
    var candidate: ResourceScope?
    var delta: [ObjectIdentifier: Any] = [:]

    func rollback(in manager: ModoraManager) {
        candidate?.release()
        candidate = nil
        delta.removeAll()
    }
}
