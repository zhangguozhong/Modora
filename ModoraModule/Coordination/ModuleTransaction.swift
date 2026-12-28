import ModoraCore
import ModoraPresentation
import Foundation

extension OperationTransaction {
    /// 命中已创建实例时无需建立计划。窗口串行执行事务，首次构造前的创建序列
    /// 仍是本次操作的起点。后续页面追加依赖时复用同一个起点和准备进度。
    func modules(in manager: ModoraManager) -> ModuleTransaction {
        if let modules = moduleParticipant as? ModuleTransaction {
            return modules
        }
        let modules = ModuleTransaction(manager)
        moduleParticipant = modules
        return modules
    }
}

@MainActor
final class ModuleTransaction: ModuleTransactionParticipant {
    // 当前路径只用于递归环检测。实例表供兄弟分支复用，计划按提供者优先的顺序追加。
    var dependencyResolutionPath: [ModuleDescriptor] = []
    var pendingInstances: [ModuleDescriptor.ID: any ApplicationModule] = [:]
    var pendingActivationOrder: [ModuleDescriptor] = []
    private let creationCheckpoint: Int
    private var priorMetrics: [ModuleDescriptor.ID: ModuleStartupMetrics] = [:]
    private var preparedCount = 0

    init(_ manager: ModoraManager) {
        creationCheckpoint = manager.storage.creationOrder.count
    }

    var hasPendingInstances: Bool {
        !pendingInstances.isEmpty
    }

    /// 实例注入时尚未进入计划，直接卸载须检查实例表。已创建的节点虽已离开实例表，
    /// 仍属于本事务的补偿范围，级联卸载必须核对完整计划。
    func isAffected(
        by id: ModuleDescriptor.ID,
        policy: ModuleUnloadPolicy,
        graph: DependencyGraph
    ) -> Bool {
        if pendingInstances[id] != nil {
            return true
        }
        guard policy == .cascade, !pendingActivationOrder.isEmpty else {
            return false
        }
        let consumers = graph.transitiveConsumers(of: [id])
        return pendingActivationOrder.contains {
            consumers.contains($0.id)
        }
    }

    /// 恢复旧业务的逐节点激活顺序。上游创建及生命周期同步完成，才允许下游 prepare。
    /// 对同一次页面构造追加的依赖只处理新后缀，不重复创建第一批已就绪实例。
    func prepare(_ transaction: OperationTransaction, in manager: ModoraManager) async throws {
        guard preparedCount < pendingActivationOrder.count else {
            return
        }
        for entry in pendingActivationOrder.dropFirst(preparedCount) {
            try transaction.validate(in: manager)
            guard let instance = pendingInstances[entry.id] else {
                throw CancellationError()
            }
            let start = DispatchTime.now().uptimeNanoseconds
            do {
                try await manager.runModuleWork(
                    instance,
                    item: entry,
                    transaction: transaction,
                    deadline: manager.configuration.timeout.modulePreparation.map(
                        OperationDeadline.init
                    )
                ) {
                    try await instance.prepare()
                }
            } catch {
                try transaction.validate(in: manager)
                throw ModoraError.initializationFailed(module: entry.type, underlying: error)
            }
            try transaction.validate(in: manager)
            try create(
                entry,
                instance: instance,
                in: manager,
                transaction: transaction,
                start: start
            )
            preparedCount += 1
        }
    }

    /// 先把对象移入可补偿的创建序列，再触发可能同步重入的通知。
    /// 耗时包含创建、状态同步及事件处理，排除等待上游和页面绘制的时间。
    private func create(
        _ entry: ModuleDescriptor,
        instance: any ApplicationModule,
        in manager: ModoraManager,
        transaction: OperationTransaction,
        start: UInt64
    ) throws {
        let prepared = DispatchTime.now().uptimeNanoseconds
        priorMetrics[entry.id] = manager.startupMetrics[entry.id]
        pendingInstances[entry.id] = nil
        manager.storage.creationOrder.append(entry)
        manager.instances[entry.id] = instance
        try transaction.validate(in: manager)
        manager.moduleStates[entry.id] = .ready
        try transaction.validate(in: manager)
        guard let created = manager.dispatchLifecycleEvent(.create, to: entry) else {
            throw CancellationError()
        }
        try transaction.validate(in: manager)
        let end = DispatchTime.now().uptimeNanoseconds
        let metrics = ModuleStartupMetrics(
            preparationDuration: Double(prepared - start) / 1e9,
            creationDuration: Double(created - prepared) / 1e9,
            lifecycleDuration: Double(end - created) / 1e9,
            totalDuration: Double(end - start) / 1e9
        )
        manager.startupMetrics[entry.id] = metrics
        manager.startupDurations[entry.id] = metrics.totalDuration
        try transaction.validate(in: manager)
    }

    /// 逆序释放尚未发布的候选实例，再按依赖图撤销已经完成创建的后缀。
    func rollback(in manager: ModoraManager) {
        for entry in pendingActivationOrder.reversed() {
            guard let instance = pendingInstances.removeValue(forKey: entry.id) else {
                continue
            }
            manager.retireOrigin(entry.id)
            let actions = manager.storage.cleanup.removeValue(forKey: entry.id)
            // 事务马上还原服务快照，另行保留该实例的模块缓存直至销毁通知结束。
            let resources = manager.serviceCache?.detach(entry.id)
            // 尚未发布的实例也可能仍在 prepare。先摘除逻辑身份，实际销毁等待业务任务退出。
            manager.events.pool.retire(
                entry.id,
                graph: manager.dependencies.graph,
                live: manager.instances
            ) {
                withExtendedLifetime(resources) {
                    actions?.release()
                    instance.moduleWillDestroy()
                    _ = instance.handle(.destroy)
                    actions?.invalidate()
                }
            }
            manager.moduleStates[entry.id] = .failed
            manager.dependencies.remove(entry.id)
        }
        let created = Array(manager.storage.creationOrder.dropFirst(creationCheckpoint))
        manager.releaseBatch(manager.dependencies.graph.releaseOrder(created))
        for entry in created {
            manager.startupMetrics[entry.id] = priorMetrics[entry.id]
            manager.startupDurations[entry.id] = priorMetrics[entry.id]?.totalDuration
        }
    }
}
