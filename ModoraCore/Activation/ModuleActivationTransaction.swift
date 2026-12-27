import Foundation

/// 一次打开、预热或事件唤醒独享一个事务。队列保证同一管理器一次只执行一个事务。
/// 服务容器使用写时复制，回滚恢复映射，不会撤销已提交对象内部的外部副作用。
@MainActor
final class ModuleActivationTransaction {
    let activatingModuleID: ModuleDescriptor.ID
    let intent: ActivationIntent
    let generation: UUID
    let originalServices: ServiceContainer
    let creationCheckpoint: Int

    // 当前递归路径用于检测依赖环，待发布表让不同分支能复用共同提供者。
    var dependencyResolutionPath: [ModuleDescriptor] = []
    var pendingInstances: [ModuleDescriptor.ID: any ApplicationModule] = [:]
    var pendingActivationOrder: [ModuleDescriptor] = []
    var renderingToken: UUID?
    var pendingRedirects: [any ModuleRoute] = []
    private(set) var isCancelled = false
    private var preparationTask: Task<Void, Error>?

    init(item: ModuleDescriptor, intent: ActivationIntent, manager: ModoraManager) {
        activatingModuleID = item.id
        self.intent = intent
        generation = manager.contextGeneration
        originalServices = manager.serviceContainer
        creationCheckpoint = manager.liveModulesInCreationOrder.count
    }

    func cancel() {
        isCancelled = true
        preparationTask?.cancel()
    }

    /// 在变更索引之前中断受卸载影响的事务，其他页面的准备可正常完成。
    func cancelIfAffected(
        by id: ModuleDescriptor.ID,
        policy: ModuleUnloadPolicy,
        graph: DependencyGraph
    ) {
        if pendingInstances[id] != nil || activatingModuleID == id
            || (policy == .cascade
                && !graph.transitiveConsumers(of: [id]).isDisjoint(
                    with: pendingActivationOrder.map(\.id)
                ))
        {
            cancel()
        }
    }

    func isCurrent(in manager: ModoraManager) -> Bool {
        !isCancelled && generation == manager.contextGeneration && manager.activation === self
    }

    /// 截止检查可能同步触发 completion 和重入，检查之后再判断事务有效性。
    func validate(in manager: ModoraManager) throws {
        if let id = intent.preparingEventID {
            guard let request = manager.events.pending[id], request.checkDeadline() else {
                throw CancellationError()
            }
        }
        guard isCurrent(in: manager) else {
            throw CancellationError()
        }
    }

    /// 依赖顺序已在注入期间建立。每个事务最多分配一个准备任务，热路径无需创建子任务。
    func prepare(in manager: ModoraManager) async throws {
        guard !pendingActivationOrder.isEmpty else {
            return
        }
        let task = Task { @MainActor in
            for entry in self.pendingActivationOrder {
                try self.validate(in: manager)
                try Task.checkCancellation()
                guard let instance = self.pendingInstances[entry.id] else {
                    throw CancellationError()
                }
                let start = DispatchTime.now().uptimeNanoseconds
                do {
                    try await instance.prepare()
                } catch {
                    throw ModoraError.initializationFailed(module: entry.type, underlying: error)
                }
                try Task.checkCancellation()
                try self.validate(in: manager)
                self.pendingInstances[entry.id] = nil
                manager.instances[entry.id] = instance
                manager.liveModulesInCreationOrder.append(entry)
                manager.moduleStates[entry.id] = .ready
                manager.dispatchLifecycleEvent(.create, to: entry)
                manager.startupDurations[entry.id] =
                    Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            }
        }
        preparationTask = task
        defer {
            preparationTask = nil
        }
        try await task.value
    }

    /// 清理本次创建但未发布的实例，再按依赖顺序撤销已发布部分。旧页面及其服务保持原状。
    func rollback(in manager: ModoraManager) {
        if generation == manager.contextGeneration {
            manager.exitingToken = nil
        }
        for entry in pendingActivationOrder.reversed() {
            guard let instance = pendingInstances.removeValue(forKey: entry.id) else {
                continue
            }
            manager.cleanupActionsByModule.removeValue(forKey: entry.id)?.release()
            instance.moduleWillDestroy()
            _ = instance.handle(.destroy)
            manager.moduleStates[entry.id] = .failed
            manager.graph.remove(entry.id)
        }
        let created = Array(manager.liveModulesInCreationOrder.dropFirst(creationCheckpoint))
        for entry in manager.graph.releaseOrder(created) {
            manager.releaseModuleInstance(entry, preservingHistory: true)
            manager.startupDurations[entry.id] = nil
        }
        manager.serviceContainer = originalServices
        manager.applicationContext.serviceStore.prune()
    }
}
