import Foundation

/// 只标记同一窗口中由业务回调衍生的命令。队列和子任务可以持有凭据，
/// 凭据不反向引用事务，避免一个延迟执行的任务把已退出页面一直保留。
@MainActor
final class OperationOrigin {
    @TaskLocal
    static var current: OperationOrigin?
    weak var manager: ModoraManager?
    /// 实例凭据只持有布尔状态。旧任务可以留存凭据，不能借此保活模块或管理器。
    final class Instance {
        var retired = false
    }
    private let instance: Instance?
    private let transaction: OperationOrigin?
    private let generation: UUID
    private var cancelled = false
    var revoked: Bool {
        cancelled || manager?.contextGeneration != generation || instance?.retired == true
            || transaction?.cancelled == true
    }
    func revoke() {
        cancelled = true
    }
    init(_ manager: ModoraManager, instance: Instance? = nil, transaction: OperationOrigin? = nil) {
        self.manager = manager
        self.generation = manager.contextGeneration
        self.instance = instance
        self.transaction = transaction
    }

    static func source(in manager: ModoraManager) -> OperationOrigin? {
        guard current?.manager === manager else {
            return nil
        }
        return current
    }
}

/// 一次打开、预热或事件唤醒独享一个事务。队列保证同一管理器一次只执行一个事务。
/// 服务容器使用写时复制，回滚恢复映射，不会撤销已提交对象内部的外部副作用。
@MainActor
final class OperationTransaction {
    let activatingModuleID: ModuleDescriptor.ID
    let intent: ActivationIntent
    let generation: UUID
    let originalServices: ServiceContainer
    let creationCheckpoint: Int

    // 当前递归路径用于检测依赖环，待发布表让不同分支能复用共同提供者。
    var dependencyResolutionPath: [ModuleDescriptor] = []
    var pendingInstances: [ModuleDescriptor.ID: any ApplicationModule] = [:]
    var pendingActivationOrder: [ModuleDescriptor] = []
    var candidatePage: PageScope?
    /// 候选页面失败后可整体释放，已展示页面和外部绑定则只能撤销本次增量。
    /// 同一操作只解析一个页面，嵌套工厂必须先查这份增量，保证每个键只构造一次。
    var pageDelta: [ObjectIdentifier: Any] = [:]
    /// 仅记录本事务首次取得且尚未发布的条目。条目不强持有窗口租约，回滚仍可立即清理。
    var acquiredEntries: [SharedServiceEntry] = []
    private var preparedCount = 0
    private var priorMetrics: [ModuleDescriptor.ID: ModuleStartupMetrics] = [:]
    let origin: OperationOrigin
    /// 延迟服务可能有多个等待者，最后一个有效请求消失后禁止继续创建和提交。
    var permitted: (() -> Bool)?
    private var finished = false
    var renderingToken: UUID?
    var pendingRedirects: [any ModuleRoute] = []
    private(set) var isCancelled = false
    private var preparationTask: Task<Void, Error>?

    // 服务和模块共用解析路径，跨域循环必须先于待提交实例复用被发现。
    var factoryPath: [Any.Type] = []
    /// 仅在同步构造应用级服务时开启。嵌套工厂调用结束即恢复父级记录。
    var sharedDependencies: SharedDependencies?
    /// 大部分请求只接触一个提供者，首个标识直接存储。更多依赖才分配集合。
    private var firstProvider: ObjectIdentifier?
    private var otherProviders: Set<ObjectIdentifier> = []
    func touch(_ id: ObjectIdentifier) {
        if firstProvider == nil {
            firstProvider = id
        } else if firstProvider != id {
            otherProviders.insert(id)
        }
    }

    convenience init(item: ModuleDescriptor, intent: ActivationIntent, manager: ModoraManager) {
        self.init(root: item.id, intent: intent, manager: manager)
    }
    init(root: ObjectIdentifier, intent: ActivationIntent, manager: ModoraManager) {
        origin = OperationOrigin(manager)
        activatingModuleID = root
        self.intent = intent
        generation = manager.contextGeneration
        originalServices = manager.serviceContainer
        creationCheckpoint = manager.storage.creationOrder.count
    }

    /// 提交点后由导航器控制交付时机，不能再用准备阶段的快照回滚已提交页面。
    var hasCommittedPresentation = false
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
        if firstProvider == id || otherProviders.contains(id) || pendingInstances[id] != nil
            || activatingModuleID == id
            || candidatePage?.providers.contains(id) == true
            || (policy == .cascade
                && !graph.transitiveConsumers(of: [id]).isDisjoint(
                    with: pendingActivationOrder.map(\.id)
                ))
        {
            cancel()
        }
    }

    func isCurrent(in manager: ModoraManager) -> Bool {
        !isCancelled && permitted?() != false && generation == manager.contextGeneration
            && manager.currentOperation === self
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

    /// 恢复旧业务的逐节点激活顺序。上游创建及生命周期同步完成，才允许下游 prepare。
    /// 对同一次页面构造追加的依赖只处理新后缀，不重复创建第一批已就绪实例。
    func prepare(in manager: ModoraManager) async throws {
        guard preparedCount < pendingActivationOrder.count else {
            return
        }
        let task = Task { @MainActor in
            for entry in self.pendingActivationOrder.dropFirst(self.preparedCount) {
                try self.validate(in: manager)
                try Task.checkCancellation()
                guard let instance = self.pendingInstances[entry.id] else {
                    throw CancellationError()
                }
                let start = DispatchTime.now().uptimeNanoseconds
                let context = ServiceResolution(manager)
                do {
                    defer {
                        context.finish()
                    }
                    try await ServiceResolution.$current.withValue(context) {
                        let source = manager.callbackOrigin(entry.id)
                        try await OperationOrigin.$current.withValue(source) {
                            try await instance.prepare()
                        }
                    }
                } catch {
                    try self.validate(in: manager)
                    throw ModoraError.initializationFailed(module: entry.type, underlying: error)
                }
                try Task.checkCancellation()
                try self.validate(in: manager)
                try self.create(entry, instance: instance, in: manager, start: start)
                self.preparedCount += 1
            }
        }
        preparationTask = task
        defer {
            preparationTask = nil
        }
        try await task.value
    }

    /// 先把对象移入可补偿的创建序列，再触发可能同步重入的通知。
    /// 耗时包含创建、状态同步及事件处理，排除等待上游和页面绘制的时间。
    private func create(
        _ entry: ModuleDescriptor,
        instance: any ApplicationModule,
        in manager: ModoraManager,
        start: UInt64
    ) throws {
        let prepared = DispatchTime.now().uptimeNanoseconds
        priorMetrics[entry.id] = manager.startupMetrics[entry.id]
        pendingInstances[entry.id] = nil
        manager.storage.creationOrder.append(entry)
        manager.instances[entry.id] = instance
        try validate(in: manager)
        manager.moduleStates[entry.id] = .ready
        try validate(in: manager)
        guard let created = manager.dispatchLifecycleEvent(.create, to: entry) else {
            throw CancellationError()
        }
        try validate(in: manager)
        let end = DispatchTime.now().uptimeNanoseconds
        let metrics = ModuleStartupMetrics(
            preparationDuration: Double(prepared - start) / 1e9,
            creationDuration: Double(created - prepared) / 1e9,
            lifecycleDuration: Double(end - created) / 1e9,
            totalDuration: Double(end - start) / 1e9
        )
        manager.startupMetrics[entry.id] = metrics
        manager.startupDurations[entry.id] = metrics.totalDuration
        try validate(in: manager)
    }

    /// 逻辑提交后只处理后续命令。共享服务直到当前操作确认成功才对其他窗口可见。
    func commit(in manager: ModoraManager) {
        guard !finished else {
            return
        }
        finished = true
        if !acquiredEntries.isEmpty {
            manager.applicationContext.serviceStore.commit(acquiredEntries)
        }
    }

    /// 清理本次创建但未发布的实例，再按依赖顺序撤销已发布部分。旧页面及其服务保持原状。
    func rollback(in manager: ModoraManager) {
        guard !finished else {
            return
        }
        finished = true
        origin.revoke()
        candidatePage?.release()
        candidatePage = nil
        if generation == manager.contextGeneration {
            manager.exitingToken = nil
        }
        for entry in pendingActivationOrder.reversed() {
            guard let instance = pendingInstances.removeValue(forKey: entry.id) else {
                continue
            }
            manager.retireOrigin(entry.id)
            let actions = manager.storage.cleanup.removeValue(forKey: entry.id)
            actions?.release()
            instance.moduleWillDestroy()
            _ = instance.handle(.destroy)
            actions?.invalidate()
            manager.moduleStates[entry.id] = .failed
            manager.dependencies.remove(entry.id)
        }
        let created = Array(manager.storage.creationOrder.dropFirst(creationCheckpoint))
        manager.releaseBatch(manager.dependencies.graph.releaseOrder(created))
        for entry in created {
            manager.startupMetrics[entry.id] = priorMetrics[entry.id]
            manager.startupDurations[entry.id] = priorMetrics[entry.id]?.totalDuration
        }
        manager.serviceContainer = originalServices
        manager.applicationContext.serviceStore.prune()
    }
}
