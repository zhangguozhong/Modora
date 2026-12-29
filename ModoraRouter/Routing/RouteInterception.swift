import Foundation
import ModoraCore

public enum RouteOrigin: Sendable { case application, deepLink }
public enum RouteIntent: Sendable { case open, back, resolve, perform }
public enum RouteAccessError: Error, Equatable, Sendable {
    case denied, incompatibleDecision, redirectLoop, limitExceeded, timeout, expired
}

/// 仅表示等待条件。不得以用户凭据作为条件名，同一管理器内相同条件只保留最新展示。
public struct RouteRequirement: Hashable, Sendable {
    public let name: String
    public init(_ name: String) { self.name = name }
}

public struct RouteInterceptionContext {
    public let id: UUID
    public let origin: RouteOrigin
    public let intent: RouteIntent
    public let route: (any ModuleRoute)?
    public let destination: ModuleDescriptor
    public let redirects: Int
}
public enum RouteDecision {
    case allow, reject
    case redirect(any ModuleRoute)
    case suspend(RouteRequirement)
}

@MainActor
public protocol RouteInterceptor {
    /// 只做判断，不在这里发起导航。每次恢复或重定向都从首个检查重新开始。
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision
}

/// 仅控制同一窗口内尚未进入事务的普通导航。结果交互、取值和操作不参与排序。
public enum RouteReviewOrder: Sendable {
    /// 与 1.2.0 一致，检查完成即可回队。
    case completionOrder
    /// 允许并行检查，按提交顺序放行。暂停请求暂时让出位置，以便展示登录页。
    case submissionOrder
    /// 新导航替换尚在审核、排队放行或等待凭证的旧导航。
    case latestOnly
}

/// 对外只暴露固定分类，避免业务错误文本携带链接、参数或登录凭据。
public enum RouteReviewFailure: Sendable, Equatable {
    case denied, replaced, cancelled, checkTimeout, suspensionTimeout
    case scheduling(RequestFailure)
    case invalidDecision, redirectLoop, limitExceeded, expired, other
    fileprivate init(_ error: Error, suspended: Bool) {
        switch error {
        case is CancellationError: self = .cancelled
        case RequestFailure.replaced: self = .replaced
        case let reason as RequestFailure: self = .scheduling(reason)
        case RouteAccessError.timeout: self = suspended ? .suspensionTimeout : .checkTimeout
        case RouteAccessError.denied: self = .denied
        case RouteAccessError.incompatibleDecision: self = .invalidDecision
        case RouteAccessError.redirectLoop: self = .redirectLoop
        case RouteAccessError.limitExceeded: self = .limitExceeded
        case RouteAccessError.expired: self = .expired
        default: self = .other
        }
    }
}

public struct RouteReviewEvent: Sendable {
    public enum State: Sendable {
        case checking, redirected, suspended, resumed, admitted, failed, cancelled
    }
    public let id: UUID
    public let state: State
    public let failure: RouteReviewFailure?
    public let origin: RouteOrigin
}

/// 每次暂停生成独立凭证。只弱引用审核器，不保留路由、页面或业务参数。
@MainActor
public final class RouteSuspension {
    public let requirement: RouteRequirement
    public let requestID: UUID
    private weak var policy: RoutePolicy?
    fileprivate init(_ key: RouteRequirement, _ id: UUID, _ policy: RoutePolicy) {
        requirement = key
        requestID = id
        self.policy = policy
    }
    @discardableResult
    public func resume() -> Bool { policy?.wake(self, cancel: false) ?? false }
    @discardableResult
    public func cancel() -> Bool { policy?.wake(self, cancel: true) ?? false }
}

public struct RouteReviewOptions {
    public var order: RouteReviewOrder = .completionOrder
    public var checkTimeout: TimeInterval = 15
    public var suspensionTimeout: TimeInterval = 120
    /// 外部跳转须由宿主逐跳授权，避免已开放的链接绕过内部页面保护。
    public var permitsExternalRedirect:
        (@MainActor (RouteInterceptionContext, any ModuleRoute) -> Bool)?
    public var observe: (@MainActor (RouteReviewEvent) -> Void)?
    public init() {}
}

extension ModoraManager {
    /// 每个窗口单独设置。替换策略时旧的审核与凭证全部失效。
    public func setRouteInterceptors(
        _ checks: [any RouteInterceptor],
        options: RouteReviewOptions = .init(),
        onSuspend: (@MainActor (RouteSuspension) -> Void)? = nil
    ) {
        guard acceptsInput else { return }
        let prior = commandReview
        commandReview = checks.isEmpty ? nil : RoutePolicy(self, checks, options, onSuspend)
        prior?.invalidate(nil)
    }
}

@MainActor
private final class Review {
    let request: ScheduledRequest
    let generation: UUID
    let send: @MainActor (OperationCommand) -> Void
    var command: OperationCommand
    var task: Task<Void, Never>?
    var ticket: RouteSuspension?
    var deferred = false
    var ordered = false
    var waitingTurn = false
    var approved = false
    var visited = Set<ObjectIdentifier>()
    var affected = Set<ObjectIdentifier>()
    var source: ModuleRouter?
    var backing = false
    var backID: ObjectIdentifier?
    var token: UUID?
    var redirects = 0
    var resumptions = 0
    init(
        _ request: ScheduledRequest,
        _ generation: UUID,
        _ command: OperationCommand,
        _ send: @escaping @MainActor (OperationCommand) -> Void
    ) {
        self.request = request
        self.generation = generation
        self.command = command
        self.send = send
    }
}

/// 审核只暂存命令，绝不创建模块、服务作用域或事务。所有终态都通过原调度请求结算。
@MainActor
private final class RoutePolicy: CommandReview {
    weak var manager: ModoraManager?
    let checks: [any RouteInterceptor]
    let options: RouteReviewOptions
    let suspended: (@MainActor (RouteSuspension) -> Void)?
    var active: [UUID: Review] = [:]
    private var checksWaiting: [CheckedContinuation<Bool, Never>] = []
    /// 审核本身可能忽略取消。等待调度器状态转换，不直接等待业务 Task.value。
    func waitForChecks() async -> Bool {
        guard active.values.contains(where: { $0.task != nil }) else { return false }
        return await withCheckedContinuation { checksWaiting.append($0) }
    }
    private func signal() {
        let waiters = checksWaiting
        checksWaiting.removeAll()
        for waiter in waiters { waiter.resume(returning: true) }
    }
    var tasks = 0
    init(
        _ manager: ModoraManager,
        _ checks: [any RouteInterceptor],
        _ options: RouteReviewOptions,
        _ suspended: (@MainActor (RouteSuspension) -> Void)?
    ) {
        self.manager = manager
        self.checks = checks
        self.options = options
        self.suspended = suspended
    }

    deinit {
        // 宿主可能直接释放管理器，未必先发送断窗事件。此时 settled 弱引用的审核器
        // 已失效，必须主动取消业务任务并结算每个请求，防止外部句柄永远处于等待中。
        let remaining = active
        if !remaining.isEmpty {
            Task { @MainActor in
                for flow in remaining.values {
                    flow.task?.cancel()
                    flow.request.reject(CancellationError())
                }
            }
        }
    }

    private func valid(_ flow: Review) -> Bool {
        guard let manager, manager.contextGeneration == flow.generation, !manager.isDisconnected,
            !flow.request.done, manager.commandReview === self,
            !flow.backing || manager.presentation?.token == flow.token,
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

    /// 放行一个已批准的队首，直到其回到调度器或被取消才移动下一位。
    /// 等待排序的请求沿用队列预算，任何终态都必须推动后继，避免取消队首造成永久阻塞。
    private func advance() {
        guard options.order == .submissionOrder, manager?.commandReview === self,
            let first = active.values.filter({ $0.ordered && $0.ticket == nil && !$0.deferred })
                .min(by: { $0.request.sequence < $1.request.sequence }),
            first.waitingTurn
        else { return }
        first.waitingTurn = false
        first.request.expireIfNeeded()
        guard !first.request.done else { return }
        first.send(first.command)
    }

    private func emit(
        _ request: ScheduledRequest,
        _ state: RouteReviewEvent.State,
        failure: RouteReviewFailure? = nil
    ) {
        guard let observer = options.observe else { return }
        let event = RouteReviewEvent(
            id: request.id,
            state: state,
            failure: failure,
            origin: request.external ? .deepLink : .application
        )
        Task { @MainActor in observer(event) }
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
        let flow = active[request.id] ?? Review(request, manager.contextGeneration, command, resume)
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
            guard let entry = manager.history.entries.last else {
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
        guard tasks < limit else {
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
            old.task?.cancel()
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
        tasks += 1
        // 不把调度器或带 continuation 的命令捕获到业务等待中。无写权限也会传递给子任务。

        let current = SceneOrigin(manager, generation: flow.generation)
        flow.task = Task { @MainActor [weak self, weak flow, checks] in
            defer { self?.tasks -= 1 }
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

    private func enqueue(_ flow: Review) {
        guard valid(flow) else {
            flow.request.reject(RouteAccessError.expired)
            return
        }
        flow.request.waitForReview(manager?.configuration.timeout.queueWait)
        if flow.approved && flow.ordered && options.order == .submissionOrder {
            flow.waitingTurn = true
            advance()
        } else {
            flow.send(flow.command)
        }
    }

    private func apply(
        _ decision: RouteDecision,
        _ context: RouteInterceptionContext,
        _ flow: Review
    ) {
        flow.task = nil
        signal()
        let request = flow.request
        request.expireIfNeeded()
        guard let manager, valid(flow) else {
            request.reject(RouteAccessError.expired)
            return
        }
        switch decision {
        case .allow:
            flow.approved = true
            enqueue(flow)
        case .reject: request.reject(RouteAccessError.denied)
        case .redirect(let next):
            guard case .route(let old, let source) = flow.command, !(old is any ResultRoute),
                !(next is any ResultRoute)
            else {
                request.reject(RouteAccessError.incompatibleDecision)
                return
            }
            guard
                context.origin != .deepLink
                    || SceneOrigin.$reviewing.withValue(
                        true,
                        operation: { options.permitsExternalRedirect?(context, next) == true }
                    )
            else {
                request.reject(RouteAccessError.denied)
                return
            }
            guard flow.visited.insert(ObjectIdentifier(type(of: next))).inserted else {
                request.reject(RouteAccessError.redirectLoop)
                return
            }
            guard request.depth < manager.configuration.maximumNavigationHops - 1 else {
                request.reject(RouteAccessError.limitExceeded)
                return
            }
            // 先解析新目标，卸载命令即使在回队之前到达也能撤销整条链。
            do {
                let match = try manager.catalog.routes.lookup(type(of: next)).get()
                guard !match.destination.isAction else {
                    throw RouteAccessError.incompatibleDecision
                }
                flow.affected.insert(match.registration.id)
                if let id = match.source { flow.affected.insert(id) }
            } catch {
                request.reject(error)
                return
            }
            request.depth += 1
            flow.redirects += 1
            flow.command = .route(next, source)
            emit(request, .redirected)
            enqueue(flow)
        case .suspend(let key):
            guard case .route = flow.command, let suspended, !key.name.isEmpty else {
                request.reject(RouteAccessError.incompatibleDecision)
                return
            }
            guard flow.resumptions < manager.configuration.maximumNavigationHops else {
                request.reject(RouteAccessError.limitExceeded)
                return
            }
            for prior in active.values
            where prior.ticket?.requirement == key
                && prior.request.sourceGroup == request.sourceGroup
                && prior.source?.token == flow.source?.token
            {
                // 以首次提交顺序决定替换关系，慢检查不能覆盖后来提交的等待。
                if prior.request.sequence > request.sequence {
                    request.reject(RequestFailure.replaced)
                    return
                }
                prior.request.reject(RequestFailure.replaced)
            }
            let handle = RouteSuspension(key, request.id, self)
            flow.ticket = handle
            request.waitForReview(
                options.suspensionTimeout,
                phase: .suspension,
                error: RouteAccessError.timeout
            )
            request.expireIfNeeded()
            guard !request.done else { return }
            emit(request, .suspended)
            advance()
            suspended(handle)
        }
    }

    func wake(_ handle: RouteSuspension, cancel: Bool) -> Bool {
        guard manager?.acceptsInput == true, let flow = active[handle.requestID],
            flow.ticket === handle
        else { return false }
        flow.request.expireIfNeeded()
        guard valid(flow) else {
            flow.request.reject(RouteAccessError.expired)
            return false
        }
        flow.ticket = nil
        if cancel {
            flow.request.reject(CancellationError())
        } else {
            flow.resumptions += 1
            emit(flow.request, .resumed)
            enqueue(flow)
        }
        return true
    }
}
