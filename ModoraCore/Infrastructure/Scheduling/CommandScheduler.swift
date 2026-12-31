import Foundation

/// Core 只认识命令和一次性回队入口。审核器由可选功能注入，不需要 Core 依赖 Router。
@MainActor
package protocol CommandReview: AnyObject {
    func admits(
        _ request: ScheduledRequest,
        command: OperationCommand,
        resume: @escaping @MainActor (OperationCommand) -> Void
    ) -> Bool
    /// 窗口完成激活后，通知可选审核器继续尚未进入事务的命令。
    func didActivate()
    /// 失活意图立即生效，即使队列正在等待上一条异步命令。
    func willDeactivate()
    func waitForChecks() async -> Bool
    func invalidate(_ victims: Set<ModuleDescriptor.ID>?)
}

/// 一个管理器拥有一个主执行器调度器。队列本身不理解窗口和服务状态。
/// 等待业务准备期间继续接收入队操作，但不会同时启动第二个消费者。
@MainActor
package final class CommandScheduler {
    /// 入队时保留来源而不延迟入队，确保用户点击和事务命令仍按真实时间排序。
    private final class Scheduled {
        var payload: OperationCommand?
        let origin: OperationOrigin?
        let request: ScheduledRequest?
        init(command: OperationCommand, origin: OperationOrigin?, request: ScheduledRequest?) {
            self.payload = command
            self.origin = origin
            self.request = request
        }
    }
    private(set) var running: ScheduledRequest?

    /// 在创建事务前就可能发生路由或服务查找失败。只更新当前请求，不重复触发业务错误回调。
    package func recordFailure(_ error: Error) {
        if running?.failure == nil {
            running?.failure = error
        }
    }

    private var sequence: UInt64 = 0
    /// 业务在构建页面或生命周期中再次发起的导航也计入同一跳数预算。
    /// 仅传递值，避免派生任务保活请求或管理器。
    private struct Chain: Sendable {
        let generation: UUID
        let depth: Int
        let group: UUID?
        @TaskLocal
        static var current: Chain?
    }
    private var waiting = 0
    private var discarded = 0
    private var commandQueue = FIFOQueue<Scheduled>()
    /// 激活时恢复的请求优先于后续点击，但仍须经过跳数限制和来源校验。
    private var resumed: Scheduled?
    func resumeNavigation(
        _ command: OperationCommand,
        source: OperationOrigin?,
        request: ScheduledRequest?
    ) {
        resumed = Scheduled(command: command, origin: source, request: request)
    }
    var count: Int {
        commandQueue.count - discarded + (resumed == nil ? 0 : 1)
    }
    private func nextCommand() -> Scheduled? {
        if let resumed {
            self.resumed = nil
            if resumed.origin?.revoked == true {
                resumed.request?.reject(CancellationError())
            } else {
                return resumed
            }
        }
        while let next = commandQueue.popFirst() {
            guard next.payload != nil else {
                discarded -= 1
                continue
            }
            if next.request != nil {
                waiting -= 1
                next.request?.detach = nil
            }
            if next.origin?.revoked != true {
                return next
            }
            // 失败回调派生的事件不应唤醒新的业务模块，但系统完成回调必须恰好结算一次。
            next.request?.reject(CancellationError())
            if case .event(let delivery) = next.payload {
                delivery.finish(.cancelled)
            }
        }
        return nil
    }

    /// 仅在队列完全空闲时允许同步构造环境读取独立缓存，避免越过待处理的重置命令。
    package var permitsCacheRead: Bool { commandProcessingTask == nil && count == 0 }

    private var commandProcessingTask: Task<Void, Never>?

    /// 重置时丢弃会重新创建旧业务的请求，保留必须处理的退出、事件结算和资源清理。
    func discardPendingRequests() {
        let prior = resumed
        resumed = nil
        var removed: [ScheduledRequest] = []
        commandQueue.removeAll {
            if let request = $0.request {
                request.detach = nil
                removed.append(request)
                return true
            }
            switch $0.payload {
            case .open, .route, .back, .start, .prewarm, .startSession: return true
            default: return false
            }
        }
        waiting = 0
        discarded = 0
        prior?.request?.reject(CancellationError())
        for request in removed { request.reject(ModoraError.injectionEnded) }
    }

    package func waitUntilIdle() async {
        while let commandProcessingTask {
            await commandProcessingTask.value
        }
    }

    // 合并相邻的同入口请求。由唯一工作任务消费队列，避免回调引发嵌套状态切换。
    package func submit(
        _ command: OperationCommand,
        to manager: ModoraManager,
        cancellation: OperationCancellation? = nil,
        target: ((any ModuleRoute), ModuleRouter?)? = nil
    ) {
        schedule(command, to: manager, cancellation: cancellation, target: target)
    }

    package func submitRoute(
        _ route: any ModuleRoute,
        to manager: ModoraManager,
        page: (any PageCompletion)?,
        source: ModuleRouter? = nil,
        sourceGroup: UUID? = nil,
        beforeExecution: (() -> Void)? = nil,
        completion: @escaping (Result<UUID, Error>) -> Void
    ) -> @MainActor () -> Void {
        let request = schedule(
            .route(route, source),
            to: manager,
            sourceGroup: sourceGroup,
            page: page,
            completion: completion
        )
        request?.beforeExecution = beforeExecution
        return { [weak request] in request?.cancel() }
    }

    @discardableResult
    private func schedule(
        _ command: OperationCommand,
        to manager: ModoraManager,
        cancellation: OperationCancellation? = nil,
        target: ((any ModuleRoute), ModuleRouter?)? = nil,
        sourceGroup: UUID? = nil,
        page: (any PageCompletion)? = nil,
        completion: ((Result<UUID, Error>) -> Void)? = nil
    ) -> ScheduledRequest? {
        let origin: OperationOrigin?
        switch command {
        case .dismiss, .open, .route, .start, .prewarm, .back, .startSession, .event,
            .pause, .unload, .enable, .destroy, .sweep(.memoryPressure):
            origin = OperationOrigin.current
        case .lifecycle, .reset, .sweep(.routine), .releaseScopes, .resolveService, .resolveRoute,
            .performAction:
            // 窗口边界、清理及携带 continuation 的请求必须独立结算。
            origin = nil
        }
        if case .open(let item) = command,
            commandQueue.last?.origin === origin,
            case .open(let last) = commandQueue.last?.payload, item.id == last.id
        {
            return nil
        }
        // 仅折叠相邻的普通回收。内存压力通知与用户命令必须保持原有次序。
        if case .sweep(.routine) = command, case .sweep(.routine) = commandQueue.last?.payload {
            return nil
        }
        let request: ScheduledRequest?
        switch command {
        case .open, .route, .back, .start, .prewarm, .resolveRoute, .resolveService, .performAction:
            request = ScheduledRequest(
                manager,
                cancellation: cancellation,
                page: page,
                completion: completion
            )
        default: request = nil
        }
        request?.target = target
        request?.sourceGroup = sourceGroup
        // 宿主可在提交后、消费前安装策略。序号在入队时生成，避免此时多个请求序号相同。
        if let request {
            sequence &+= 1
            request.sequence = sequence
            if manager.commandReview != nil, let parent = Chain.current,
                parent.generation == manager.contextGeneration
            {
                request.depth = parent.depth + 1
                request.sourceGroup = sourceGroup ?? parent.group
            }
        }
        return append(command, origin: origin, request: request, manager: manager, fresh: true)
    }

    @discardableResult
    private func append(
        _ command: OperationCommand,
        origin: OperationOrigin?,
        request: ScheduledRequest?,
        manager: ModoraManager,
        fresh: Bool
    ) -> ScheduledRequest? {
        if let limit = manager.configuration.maximumPendingRequests, let request,
            waiting >= max(1, limit)
        {
            request.reject(RequestFailure.capacity)
            return nil
        }
        let slot = Scheduled(command: command, origin: origin, request: request)
        commandQueue.append(slot)
        if let request {
            waiting += 1
            request.detach = { [weak slot, weak self] in
                guard let slot, let self else { return }
                self.waiting -= 1
                self.discarded += 1
                slot.payload = nil
                // 连续取消时按比例压缩空槽，避免队首挂起期间无限积累空壳。
                if self.discarded >= self.commandQueue.count - self.discarded {
                    self.commandQueue.removeAll { $0.payload == nil }
                    self.discarded = 0
                }
            }
            if fresh { request.arm(source: origin) }
        }
        guard commandProcessingTask == nil else { return request }
        commandProcessingTask = Task { [self] in
            // 消费者不继承某一个事件处理者的写入许可。
            if OperationOrigin.current != nil || ServiceResolution.current != nil {
                await OperationOrigin.$current.withValue(nil) {
                    await ServiceResolution.$current.withValue(nil) {
                        await EventExecution.$current.withValue(nil) {
                            await self.drain(for: manager)
                        }
                    }
                }
                return
            }
            if EventExecution.current == nil {
                await self.drain(for: manager)
                return
            }
            await EventExecution.$current.withValue(nil) {
                await self.drain(for: manager)
            }
        }
        return request
    }

    /// 无窗口宿主同样需要会话身份，防止旧登录的任务跨过重置边界。
    private func drain(for manager: ModoraManager) async {
        let epoch = manager.contextGeneration
        await SceneOrigin.$current.withValue(SceneOrigin(manager, generation: epoch)) {
            await drainBatch(for: manager, generation: epoch)
        }
    }

    // 限制一次连续导航的跳数，防止页面互相重定向导致队列永不结束。
    private func drainBatch(for manager: ModoraManager, generation: UUID) async {
        defer {
            commandProcessingTask = nil
        }
        var hops = 0
        while let scheduled = nextCommand() {
            guard let command = scheduled.payload else { continue }
            // 审核先于 start，等待期间保留原请求的取消观察者，且不占用消费任务。
            if let review = manager.commandReview, let request = scheduled.request {
                request.expireIfNeeded()
                guard !request.done,
                    review.admits(
                        request,
                        command: command,
                        resume: {
                            [weak self, weak manager, weak request, origin = scheduled.origin] next
                            in
                            guard let manager, let request, !request.done else { return }
                            self?.append(
                                next,
                                origin: origin,
                                request: request,
                                manager: manager,
                                fresh: false
                            )
                        }
                    )
                else { continue }
            }
            guard scheduled.request?.start() != false else {
                continue
            }
            running = scheduled.request
            defer {
                running = nil
                scheduled.request?.finish()
            }
            manager.commandSource = scheduled.origin
            defer {
                manager.commandSource = nil
            }
            switch command {
            case .route, .open, .back:
                // 尚未取得展示许可的请求不会执行页面构建，也不能消耗重定向预算。
                if manager.configuration.navigationTiming == .whenActive && !manager.canNavigate {
                    break
                }
                hops += 1
                guard hops <= manager.configuration.maximumNavigationHops else {
                    manager.reportError(
                        .navigationLimitExceeded(manager.configuration.maximumNavigationHops)
                    )
                    continue
                }
            default: break
            }
            let origin = manager.commandGeneration(command)
            if manager.commandReview != nil, let request = running {
                let chain = Chain(
                    generation: manager.contextGeneration,
                    depth: request.depth,
                    group: request.sourceGroup
                )
                await Chain.$current.withValue(chain) {
                    await SceneOrigin.$current.withValue(SceneOrigin(manager, generation: origin)) {
                        await manager.execute(command)
                    }
                }
            } else if origin == generation {
                await manager.execute(command)
            } else {
                await SceneOrigin.$current.withValue(SceneOrigin(manager, generation: origin)) {
                    await manager.execute(command)
                }
            }
        }
    }
}
