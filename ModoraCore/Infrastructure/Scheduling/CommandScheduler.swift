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
    // 独立同步操作不可继承导航请求的取消凭据或计时。
    package func separate<T>(_ body: () throws -> T) rethrows -> T {
        let saved = running
        running = nil
        defer { running = saved }
        return try body()
    }
    package private(set) var running: ScheduledRequest?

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
    package var count: Int {
        commandQueue.count - discarded + (resumed == nil ? 0 : 1)
    }
    // 同一管理器只有一个当前宿主。只保留最近的弱通知，避免为每次改栈创建等待任务。
    /// 同一批次可能有多个隐藏栈同时发生变化。每个绑定最多保留一次补查，避免最后的通知覆盖其他栈。
    private var afterBatch: [UUID: @MainActor () -> Void] = [:]
    package func notifyAfterBatch(
        for binding: UUID,
        _ notify: @escaping @MainActor () -> Void
    ) -> Bool {
        guard commandProcessingTask != nil else { return false }
        afterBatch[binding] = notify
        return true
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
        while let task = commandProcessingTask {
            await task.value
        }
    }

    // 合并相邻的同入口请求。由唯一工作任务消费队列，避免回调引发嵌套状态切换。
    package func submit(
        _ command: OperationCommand,
        to manager: ModoraManager,
        cancellation: OperationCancellation? = nil,
        target: ((any ModuleRoute), ModuleRouter?)? = nil,
        independent: (@MainActor () -> Void)? = nil
    ) {
        let r = schedule(command, to: manager, cancellation: cancellation, target: target)
        r?.independent = independent
    }

    // 展示等待刚建立时，队列中可能已有服务和释放命令。只从安全边界之前提取独立工作。
    /// 宿主等待期间只放行无页面来源的独立服务解析和资源清理。遇到重置等命令立即停止，禁止跨越事务边界。
    func resumeIndependent(_ manager: ModoraManager) {
        guard manager.pendingUI?.waiting == true else { return }
        var stop = false
        while manager.pendingUI?.waiting == true,
            let item = commandQueue.popReady({ slot in
                guard !stop, let command = slot.payload else { return false }
                switch command {
                case .releaseScopes: return true
                case .resolveService:
                    return slot.request?.independent != nil && slot.request?.sourceActivation == nil
                case .route, .open, .back: return false
                default:
                    stop = true
                    return false
                }
            })
        {
            if let request = item.request {
                waiting -= 1
                request.detach = nil
                let work = request.independent
                request.independent = nil
                guard request.start() else { continue }
                OperationOrigin.$current.withValue(nil) { work?() }
                request.finish()
            } else {
                OperationOrigin.$current.withValue(nil) {
                    manager.finishResolvedScopes(manager.releaseCoordinator.drain())
                }
            }
        }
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
        if manager.retainDepth > 0 {
            if page?.isSubscription == false {
                request?.receiver = manager.presentation?.token
            } else if page != nil {
                request?.receiver = source?.token
            }
            if request?.receiver != nil || source != nil {
                request?.sourceActivation = manager.activation
            }
        }
        request?.beforeExecution = beforeExecution
        return { [weak request] in request?.cancel() }
    }

    /// 普通返回与原生已完成返回共享审核。后者失败后必须收敛到安全占位，不能重放旧页。
    package func retainedBack(_ m: ModoraManager, _ target: UUID, native: UUID? = nil) {
        guard m.acceptsInput else { return }
        let r = schedule(.back, to: m, native: native)
        r?.destinationID = target
        r?.returnOrigin = m.activation

    }
    package func replace(_ route: any ModuleRoute, in m: ModoraManager) {
        guard m.acceptsInput else { return }
        schedule(.route(route, nil), to: m)?.replaceTop = true
    }
    func recover(_ route: any ModuleRoute, in m: ModoraManager, stamp: FallbackStamp) {
        guard m.fallbackStamp == stamp, m.presentation == nil else { return }
        m.fallbackRequest = schedule(.route(route, nil), to: m, fallbackRequest: stamp)
    }
    @discardableResult
    private func schedule(
        _ command: OperationCommand,
        to manager: ModoraManager,
        native: UUID? = nil,
        fallbackRequest: FallbackStamp? = nil,
        cancellation: OperationCancellation? = nil,
        target: ((any ModuleRoute), ModuleRouter?)? = nil,
        sourceGroup: UUID? = nil,
        page: (any PageCompletion)? = nil,
        completion: ((Result<UUID, Error>) -> Void)? = nil
    ) -> ScheduledRequest? {
        if native == nil {
            switch command {
            case .open, .route, .back: (manager.navigator as? HostCheckpoint)?.checkHost()
            default: break
            }
        }
        let origin: OperationOrigin?
        switch command {
        case .open, .route, .start, .prewarm, .back, .startSession, .event,
            .pause, .unload, .enable, .destroy, .sweep(.memoryPressure):
            // 原生离栈已发生，不能因交付回执时恰好处于另一个候选事务而被连带撤销。
            origin = native == nil ? OperationOrigin.current : nil
        case .dismiss, .lifecycle, .reset, .sweep(.routine), .releaseScopes, .resolveService,
            .resolveRoute,
            .performAction:
            // 已经发生的物理离栈只能由回执和代次判定，不能被构造函数的事务回滚撤销。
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
        if let key = PageActivation.epoch {
            request?.sourceActivation = key
        }
        switch command {
        case .route, .open, .back:
            request?.isNavigation = true
            request?.submittedAfterPop = manager.lastConfirmedPop
        default: break
        }
        request?.nativeReceipt = native
        var afterExit = false
        if let ticket = manager.pendingNative, ticket == manager.retiredTicket, origin == nil,
            PageActivation.epoch == nil, page == nil, fallbackRequest == nil, sourceGroup == nil,
            target == nil
        {
            switch command {
            case .open, .route(_, nil): afterExit = true
            default: break
            }
        }
        if manager.navigationHostClosed
            || (manager.pendingNative != nil && native == nil && !afterExit)
        {
            switch command {
            case .route, .back, .open:
                request?.reject(RequestFailure.unavailable)
                return nil
            default: break
            }
        }
        request?.fallback = fallbackRequest
        request?.target = target
        request?.sourceGroup = sourceGroup
        // 宿主可在提交后、消费前安装策略。序号在入队时生成，避免此时多个请求序号相同。
        if let request {
            sequence &+= 1
            request.sequence = sequence
            if manager.retainDepth > 0, case .route(_, .some) = command {
                request.sourceActivation = manager.activation
            }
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
        // 回退不能覆盖更新的用户意图。以受理顺序为准，不能等新页创建后才撤销。
        if fresh, request?.fallback == nil, manager.pendingNative == nil {
            switch command {
            case .open, .route, .back:
                manager.navigationSequence = request?.sequence ?? sequence
                let old = manager.fallbackRequest
                manager.fallbackRequest = nil
                old?.cancel()
            default: break
            }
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
        wake(manager)
        return request
    }
    private func wake(_ manager: ModoraManager) {
        guard commandProcessingTask == nil else { return }
        commandProcessingTask = Task { [self] in
            // 消费者不继承某一个事件处理者的写入许可。
            if PageActivation.epoch != nil || OperationOrigin.current != nil
                || ServiceResolution.current != nil
            {
                await OperationOrigin.$current.withValue(nil) {
                    await ServiceResolution.$current.withValue(nil) {
                        await EventExecution.$current.withValue(nil) {
                            await PageActivation.$epoch.withValue(nil) {
                                await self.drain(for: manager)
                            }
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
            let notify = afterBatch
            afterBatch = [:]
            for callback in notify.values { callback() }
        }
        var hops = 0
        while let scheduled = nextCommand() {
            guard let command = scheduled.payload else { continue }
            if (manager.navigationHostClosed && scheduled.request?.isNavigation == true) {
                scheduled.request?.reject(RequestFailure.replaced)
                continue
            }
            // 返回审核中保留当前命令队列，仅拦截冲突展示；其他窗口拥有独立的调度器。
            if let receipt = manager.pendingNative, scheduled.request?.nativeReceipt != receipt {
                switch command {
                case .route, .open, .back:
                    scheduled.request?.reject(RequestFailure.unavailable)
                    continue
                default: break
                }
            }
            if let r = scheduled.request, r.isNavigation,
                r.submittedAfterPop != manager.lastConfirmedPop
            {
                r.reject(RequestFailure.replaced)
                continue
            }
            if let fallback = scheduled.request?.fallback,
                fallback != manager.fallbackStamp || manager.presentation != nil
            {
                scheduled.request?.reject(RequestFailure.replaced)
                continue
            }
            if let stamp = scheduled.request?.sourceActivation, stamp != manager.activation {
                scheduled.request?.reject(RequestFailure.replaced)
                continue
            }
            if case .back = command, let r = scheduled.request {
                if r.destinationID == nil {
                    r.destinationID = manager.history.entries.last?.token
                    r.returnOrigin = manager.activation
                }
                guard r.returnOrigin == manager.activation,
                    r.destinationID == nil || r.destination(manager) != nil
                else {
                    r.reject(RequestFailure.replaced)
                    continue
                }
            }
            // 同步离开谓词必须是纯判断。先快速拒绝，再在异步审核结束后回到同一组访问复验。
            if case .back = command, let req = scheduled.request, let target = req.destinationID,
                !req.checkedDeparture
            {
                guard manager.permits(target, native: req.nativeReceipt != nil) else {
                    req.reject(RequestFailure.unavailable)
                    continue
                }
                req.checkedDeparture = true
            }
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
