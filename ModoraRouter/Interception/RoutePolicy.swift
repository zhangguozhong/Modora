import Foundation
import ModoraCore

/// 审核只暂存命令，绝不创建模块、服务作用域或事务。所有终态都通过原调度请求结算。
@MainActor
final class RoutePolicy: CommandReview {
    weak var manager: ModoraManager?
    let checks: [any RouteInterceptor]
    let options: RouteReviewOptions
    let suspended: (@MainActor (RouteSuspension) -> Void)?
    var active: [UUID: RouteReview] = [:]
    let coordinator: RequirementCoordinator?
    private var checksWaiting: [CheckedContinuation<Bool, Never>] = []
    /// 审核本身可能忽略取消。等待调度器状态转换，不直接等待业务 Task.value。
    func waitForChecks() async -> Bool {
        guard active.values.contains(where: { $0.task != nil }) else { return false }
        return await withCheckedContinuation { checksWaiting.append($0) }
    }
    func signal() {
        let waiters = checksWaiting
        checksWaiting.removeAll()
        for waiter in waiters { waiter.resume(returning: true) }
    }
    let checksBudget: ReviewTaskBudget
    init(
        _ manager: ModoraManager,
        _ checks: [any RouteInterceptor],
        _ options: RouteReviewOptions,
        _ suspended: (@MainActor (RouteSuspension) -> Void)?
    ) {
        self.manager = manager
        self.checks = checks
        self.options = options
        let window = WindowRoutingState.shared(in: manager)
        checksBudget = window.checks
        coordinator =
            options.handlers.isEmpty
            ? nil
            : RequirementCoordinator(
                budget: window.requirements,
                observer: options.observeRequirement
            )
        self.suspended = suspended
    }

    deinit {
        // 宿主可能直接释放管理器，未必先发送断窗事件。此时 settled 弱引用的审核器
        // 已失效，必须主动取消业务任务并结算每个请求，防止外部句柄永远处于等待中。
        let remaining = active
        if !remaining.isEmpty {
            Task { @MainActor in
                for flow in remaining.values {
                    SceneOrigin.$reviewing.withValue(true) { flow.task?.cancel() }
                    flow.request.reject(CancellationError())
                }
            }
        }
    }

    func valid(_ flow: RouteReview) -> Bool {
        guard let manager, manager.contextGeneration == flow.generation, !manager.isDisconnected,
            !flow.request.done, manager.commandReview === self,
            !flow.request.isNavigation
                || flow.request.submittedAfterPop == manager.lastConfirmedPop,
            flow.request.sourceActivation == nil
                || flow.request.sourceActivation == manager.activation,
            !flow.backing || manager.presentation?.token == flow.token,
            !flow.backing || flow.request.returnOrigin == nil
                || (flow.request.returnOrigin == manager.activation
                    && flow.request.destination(manager) != nil),
            flow.affected.isDisjoint(with: manager.disabledModuleIDs)
        else { return false }
        if let source = flow.source {
            return manager.acceptsRouter(source.token, generation: source.generation)
        }
        return true
    }

    func invalidate(_ victims: Set<ObjectIdentifier>?) {
        for flow in active.values
        where victims == nil || !valid(flow) || victims?.isDisjoint(with: flow.affected) == false {
            flow.request.reject(CancellationError())
        }
    }

    func admits(
        _ request: ScheduledRequest,
        command: OperationCommand,
        resume: @escaping @MainActor (OperationCommand) -> Void
    ) -> Bool {
        guard let manager else {
            request.reject(CancellationError())
            return false
        }
        let flow =
            active[request.id] ?? RouteReview(request, manager.contextGeneration, command, resume)
        let intent: RouteIntent
        var route: (any ModuleRoute)?
        var target: ModuleDescriptor?
        switch command {
        case .route(let item, let source):
            route = item
            flow.source = source
            intent = .open
        case .open(let entry):
            target = entry
            intent = .open
        case .back:
            guard let entry = request.destination(manager) else {
                if active[request.id] != nil {
                    request.reject(RequestFailure.replaced)
                    return false
                }
                return true
            }
            (target, route) = entry
            intent = .back
            guard !flow.backing || flow.backID == entry.0.id else {
                request.reject(RequestFailure.replaced)
                return false
            }
            if !flow.backing {
                flow.backID = entry.0.id
                flow.backing = true
                flow.token = manager.presentation?.token
            }
        case .resolveRoute, .performAction:
            guard let pair = request.target else {
                request.reject(RouteAccessError.denied)
                return false
            }
            (route, flow.source) = pair
            if case .performAction = command { intent = .perform } else { intent = .resolve }
        default: return true
        }
        if let route {
            do {
                let match = try manager.catalog.routes.lookup(type(of: route)).get()
                target = match.registration
                if let source = match.source { flow.affected.insert(source) }
                guard match.destination.isAction == (intent == .perform) else {
                    throw RouteAccessError.incompatibleDecision
                }
            } catch {
                request.reject(error)
                return false
            }
        }
        guard let target else {
            request.reject(RequestFailure.unavailable)
            return false
        }
        guard request.depth < manager.configuration.maximumNavigationHops else {
            request.reject(RouteAccessError.limitExceeded)
            return false
        }
        flow.affected.insert(target.id)
        guard valid(flow) else {
            request.reject(RouteAccessError.expired)
            return false
        }
        // 非展示调用没有页面覆盖关系。按窗口对普通页面及逻辑返回排序。
        flow.ordered = (intent == .open || intent == .back) && !(route is any ResultRoute)
        // 成功与实际回队之间也可能收到失活通知，必须在创建事务前再次检查。
        if flow.recoveringShared && parkIfNeeded(flow, manager) { return false }
        if (intent == .open || intent == .back) && !manager.canNavigate {
            flow.approved = false
            flow.deferred = true
            advance()
            return true
        }
        flow.deferred = false
        if flow.approved {
            active[request.id] = nil
            request.settled = nil
            advance()
            emit(request, .admitted)
            return true
        }
        let limit = manager.configuration.taskLimits.perWindow
        // 不合作的旧任务仍占用并发额度。无空位时拒绝新请求，不能同时丢弃两个请求。
        guard checksBudget.available(limit) else {
            request.reject(RequestFailure.capacity)
            return false
        }
        if flow.ordered && options.order == .latestOnly {
            for previous in active.values where previous.ordered && previous !== flow {
                guard previous.request.sequence < request.sequence else {
                    request.reject(RequestFailure.replaced)
                    return false
                }
                previous.request.reject(RequestFailure.replaced)
                // cancel 会同步执行宿主的取消回调，后者可能持有并撤销当前尚未登记的请求。
                // 已结算的请求不会再次调用 settled，绝不能放回 active 占住窗口额度。
                guard valid(flow) else {
                    request.reject(RouteAccessError.expired)
                    return false
                }
            }
        }
        guard
            active[request.id] != nil
                || active.count
                    < min(limit, max(1, manager.configuration.maximumPendingRequests ?? limit))
        else {
            request.reject(RequestFailure.capacity)
            return false
        }
        if let route { flow.visited.insert(ObjectIdentifier(type(of: route))) }
        active[request.id] = flow
        request.settled = { [weak self, id = request.id] result in
            guard let self, let old = self.active.removeValue(forKey: id) else { return }
            if let key = old.sharedKey {
                var reason: RouteReviewFailure?
                if case .failure(let error) = result {
                    reason = RouteReviewFailure(error, suspended: true)
                }
                self.coordinator?.leave(key, id: id, reason: reason)
            }
            SceneOrigin.$reviewing.withValue(true) { old.task?.cancel() }
            self.signal()
            self.advance()
            if case .failure(let error) = result {
                self.emit(
                    old.request,
                    error is CancellationError ? .cancelled : .failed,
                    failure: RouteReviewFailure(error, suspended: old.ticket != nil)
                )
            }
        }
        request.waitForReview(options.checkTimeout, phase: .review, error: RouteAccessError.timeout)
        request.expireIfNeeded()
        guard !request.done else { return false }
        emit(request, .checking)
        let context = RouteInterceptionContext(
            id: request.id,
            origin: request.external ? .deepLink : .application,
            intent: intent,
            route: route,
            destination: target,
            redirects: flow.redirects
        )
        flow.changedDuringCheck.removeAll(keepingCapacity: true)
        guard checksBudget.acquire(limit) else {
            request.reject(RequestFailure.capacity)
            return false
        }
        // 不把调度器或带 continuation 的命令捕获到业务等待中。无写权限也会传递给子任务。

        let current = SceneOrigin(manager, generation: flow.generation)
        flow.task = Task { @MainActor [weak self, weak flow, checks, checksBudget] in
            defer { checksBudget.release() }
            do {
                let decision = try await SceneOrigin.$reviewing.withValue(true) {
                    for check in checks {
                        try Task.checkCancellation()
                        let result = try await check.intercept(context)
                        if case .allow = result { continue }
                        return result
                    }
                    return RouteDecision.allow
                }
                guard let flow, !Task.isCancelled else { return }
                SceneOrigin.$current.withValue(current) { self?.apply(decision, context, flow) }
            } catch {
                flow?.request.expireIfNeeded()
                flow?.request.reject(error)
            }
        }
        return false
    }

}
