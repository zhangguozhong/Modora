import Foundation
import ModoraCore

/// Result 是交互结束时的业务结果，与构造页面时的 TypedRoute.Output 相互独立。
public protocol ResultRoute: ModuleRoute {
    associatedtype Result
}

/// 所有读取者共享同一终态。先保存结果再恢复等待者，防止同步完成与 await 顺序不同造成丢失。
@MainActor
private final class RequestCompletion<Value> {
    var outcome: Result<Value, Error>?
    var listeners: [CheckedContinuation<MainActorResult<Value>, Error>] = []
    func complete(_ result: Result<Value, Error>) {
        guard outcome == nil else { return }
        outcome = result
        let waiting = listeners
        listeners.removeAll()
        for item in waiting { item.resume(with: result.map { MainActorResult($0) }) }
    }

    func read() async throws -> Value {
        if let outcome { return try outcome.get() }
        return try await withMainActorResult { listeners.append($0) }
    }
}

/// 页面持有一次性交互结果。请求交付后，页面退出或等待方取消都可关闭通道，只有第一次终态生效。
@MainActor
private final class RouteResultChannel<Route: ResultRoute>: PageCompletion {
    let reply = RequestCompletion<Route.Result>()
    var isOpen: Bool { reply.outcome == nil }
    func cancel() { reply.complete(.failure(CancellationError())) }
}

/// 仅限无返回值的展示请求。键必须包含影响页面内容和授权的全部业务字段。
public protocol CoalescingRoute: ModuleRoute {
    var coalescingKey: AnyHashable { get }
}

/// 每个窗口独立合并尚未执行的展示请求。代次变化后，即使路由和业务键相同也不能复用旧请求。
@MainActor
final class RouteRequestCoalescer {
    struct Key: Hashable {
        let generation: UUID
        let type: ObjectIdentifier
        let value: AnyHashable
    }
    private final class Group {
        var replies: [UUID: RequestCompletion<UUID>] = [:]
        var stop: (@MainActor (UUID?) -> Void)?
    }
    private var groups: [Key: Group] = [:]

    /// 合并窗口止于执行前。一个订阅者取消只移除自己的等待，最后一个取消才撤销底层请求。
    fileprivate func join(
        _ route: any CoalescingRoute,
        _ manager: ModoraManager,
        _ reply: RequestCompletion<UUID>
    ) -> @MainActor () -> Void {
        let key = Key(
            generation: manager.contextGeneration,
            type: ObjectIdentifier(type(of: route)),
            value: route.coalescingKey
        )
        let id = UUID()
        let group = groups[key] ?? Group()
        group.replies[id] = reply
        if groups[key] == nil {
            groups[key] = group
            let remove = { @MainActor [weak self, weak group] in
                if self?.groups[key] === group { self?.groups[key] = nil }
            }
            group.stop = manager.scheduler.submitRoute(
                route,
                to: manager,
                page: nil,
                beforeExecution: remove
            ) { result in
                remove()
                let replies = group.replies.values
                group.replies.removeAll()
                for listener in replies { listener.complete(result) }
            }
        }
        return { [weak group] in
            guard let group, let item = group.replies.removeValue(forKey: id) else { return }
            item.complete(.failure(CancellationError()))
            if group.replies.isEmpty { group.stop?(nil) }
        }
    }
}

/// 只代表一次请求。令牌表示逻辑展示成功，不等待 UIKit 或 SwiftUI 动画。
@MainActor
public final class NavigationRequest {
    private let reply = RequestCompletion<UUID>()
    private weak var manager: ModoraManager?
    private var stop: (@MainActor (UUID?) -> Void)?
    /// 交付后的取消仅退订。句柄不延长已关闭页面的生命周期。
    private weak var subscription: (any PageCompletion)?
    init(rejected: Error) { reply.complete(.failure(rejected)) }
    package init(
        _ manager: ModoraManager,
        route: any ModuleRoute,
        page: (any PageCompletion)? = nil,
        source: ModuleRouter? = nil,
        sourceGroup: UUID? = nil
    ) {
        self.manager = manager
        if page?.isSubscription == true { subscription = page }
        guard manager.pendingNative == nil else {
            reply.complete(.failure(RequestFailure.unavailable))
            return
        }
        guard manager.acceptsInput else {
            reply.complete(.failure(ModoraError.injectionEnded))
            return
        }
        // 带页面来源的请求不得与无来源请求共用取消句柄和过期权限。
        if source == nil, sourceGroup == nil, page == nil, PageActivation.epoch == nil,
            OperationOrigin.current == nil,
            EventExecution.current == nil,
            !(route is any ResultRoute), !(route is any ActionRoute),
            let item = route as? any CoalescingRoute,
            (manager.navigator as? HostCheckpoint)?.nativeOrigin() == nil
        {
            let coalescer = WindowRoutingState.shared(in: manager).requestCoalescer
            let leave = coalescer.join(item, manager, reply)
            stop = { _ in leave() }
            return
        }
        stop = manager.scheduler.submitRoute(
            route,
            to: manager,
            page: page,
            source: source,
            sourceGroup: sourceGroup
        ) {
            [reply, weak page, weak manager] result in
            if let channel = page as? any RouteActivation, let manager,
                manager.pageCompletion === channel,
                case .success(let token) = result
            {
                channel.activate(token)
            }
            reply.complete(result)
        }
    }
    public var isFinished: Bool { reply.outcome != nil }
    /// 主动撤销请求。已交付页面不会被弹出，显式取消仍能退订该页的业务回调。
    public func cancel() {
        stop?(nil)
        if let subscription {
            if manager?.pageCompletion === subscription { manager?.pageCompletion = nil }
            subscription.cancel()
        }
    }

    /// 只有负责创建请求的便捷入口才在等待失败时撤销请求。直接读取 value()
    /// 的调用方仍自行持有句柄，可在等待环检查失败后选择重试或显式取消。
    package func waitForPresentation() async throws -> UUID {
        do {
            return try await value()
        } catch {
            cancel()
            throw error
        }
    }

    /// 任务取消只影响未完成的等待，绝不能在回执成功后顺带退订业务回调。
    /// 受管任务会随来源页面离开自动取消。新页已提交时仍按真实交付结果结算。
    private func cancelWait(waitingActivation: UUID?) {
        guard reply.outcome == nil else { return }
        stop?(waitingActivation)
    }

    /// 返回本次展示令牌，可与 RequestEvent.destinationPresentationID 匹配。
    /// 同一展示可能对应多个合并请求，不能用此令牌替代请求 ID。
    public func value() async throws -> UUID {
        if let outcome = reply.outcome { return try outcome.get() }
        guard let manager else { throw CancellationError() }
        let end = try ServiceResolution.beginWait(for: manager, type: NavigationRequest.self)
        defer { end?() }
        // onCancel 可能在其他执行上下文中运行，必须提前记录等待者的来源。
        let waitingActivation = PageActivation.epoch
        return try await withTaskCancellationHandler(
            operation: {
                if Task.isCancelled { cancelWait(waitingActivation: waitingActivation) }
                return try await reply.read()
            },
            onCancel: {
                Task { @MainActor in self.cancelWait(waitingActivation: waitingActivation) }
            }
        )
    }
}

public extension ModoraManager {
    /// 提交导航并立即取得可取消句柄。只需等待展示时使用 openAndWait。
    func submit(_ route: any ModuleRoute) -> NavigationRequest {
        NavigationRequest(self, route: route)
    }

    /// 等待逻辑展示交付，返回展示令牌。需要业务结果时使用 openForResult。
    func openAndWait(_ route: any ModuleRoute) async throws -> UUID {
        try Task.checkCancellation()
        return try await submit(route).waitForPresentation()
    }

    /// 提交与交互分两段等待。用户选择期间不持有事务、队列消费权或页面对象。
    func openForResult<R: ResultRoute>(_ route: R) async throws -> R.Result {
        try Task.checkCancellation()
        let resultChannel = RouteResultChannel<R>()
        let request = NavigationRequest(self, route: route, page: resultChannel)
        _ = try await request.waitForPresentation()
        return try await withTaskCancellationHandler(
            operation: {
                try await resultChannel.reply.read()
            },
            onCancel: {
                Task { @MainActor [weak self] in
                    if self?.pageCompletion === resultChannel {
                        self?.pageCompletion = nil
                    }
                    resultChannel.cancel()
                }
            }
        )
    }
}

public extension ModuleRouter {
    /// 提交带来源的请求。排队、审核与恢复时继续检查原页面身份，不能降级为无来源请求。
    /// 需要在构造页面时暂存重定向，请继续使用 open，不能在构造事务内等待自身完成。
    func submit(_ route: any ModuleRoute) -> NavigationRequest {
        guard let manager, manager.acceptsRouter(token, generation: generation) else {
            return NavigationRequest(rejected: ModoraError.injectionEnded)
        }
        return NavigationRequest(manager, route: route, source: self)
    }

    /// 等待导航交付，返回展示令牌，不等待动画或页面业务结果。
    /// 成功离开来源页时受管任务可能已取消。更新旧页 UI 前仍要检查取消状态。
    func openAndWait(_ route: any ModuleRoute) async throws -> UUID {
        try Task.checkCancellation()
        return try await submit(route).waitForPresentation()
    }

    /// 只有发起交互的当前页可以提交结果。是否返回上一页由宿主决定。
    @discardableResult
    func finish<R: ResultRoute>(_ type: R.Type, returning value: R.Result) -> Bool {
        guard let manager, manager.permitsHostAction, manager.pendingNative == nil,
            manager.acceptsInput, manager.contextGeneration == generation,
            manager.presentation?.token == token,
            let state = manager.pageCompletion as? RouteResultChannel<R>,
            state.reply.outcome == nil
        else { return false }
        manager.pageCompletion = nil
        state.reply.complete(.success(value))
        return true
    }

    func cancelResult() {
        guard let manager, manager.permitsHostAction, manager.pendingNative == nil,
            manager.acceptsInput, manager.contextGeneration == generation,
            manager.presentation?.token == token
        else { return }
        guard manager.pageCompletion?.isSubscription != true else { return }
        let result = manager.pageCompletion
        manager.pageCompletion = nil
        result?.cancel()
    }
}
