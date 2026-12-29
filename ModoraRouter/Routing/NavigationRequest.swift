import Foundation
import ModoraCore

/// Result 是交互结束时的业务结果，与构造页面时的 TypedRoute.Output 相互独立。
public protocol ResultRoute: ModuleRoute {
    associatedtype Result
}

/// 所有读取者共享同一终态。先保存结果再恢复等待者，防止同步完成与 await 顺序不同造成丢失。
@MainActor
private final class Reply<Value> {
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

@MainActor
private final class Interaction<Route: ResultRoute>: PageCompletion {
    let reply = Reply<Route.Result>()
    func cancel() { reply.complete(.failure(CancellationError())) }
}

/// 仅限无返回值的展示请求。键必须包含影响页面内容和授权的全部业务字段。
public protocol CoalescingRoute: ModuleRoute {
    var coalescingKey: AnyHashable { get }
}

@MainActor
private final class NavigationPool {
    struct Key: Hashable {
        let generation: UUID
        let type: ObjectIdentifier
        let value: AnyHashable
    }
    final class Group {
        var replies: [UUID: Reply<UUID>] = [:]
        var stop: (@MainActor () -> Void)?
    }
    var groups: [Key: Group] = [:]

    /// 合并窗口止于执行前。一个订阅者取消只移除自己的等待，最后一个取消才撤销底层请求。
    func join(
        _ route: any CoalescingRoute,
        _ manager: ModoraManager,
        _ reply: Reply<UUID>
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
            if group.replies.isEmpty { group.stop?() }
        }
    }
}

/// 只代表一次请求。令牌表示逻辑展示成功，不等待 UIKit 或 SwiftUI 动画。
@MainActor
public final class NavigationRequest {
    private let reply = Reply<UUID>()
    private weak var manager: ModoraManager?
    private var stop: (@MainActor () -> Void)?
    package init(
        _ manager: ModoraManager,
        route: any ModuleRoute,
        page: (any PageCompletion)? = nil,
        sourceGroup: UUID? = nil
    ) {
        self.manager = manager
        guard manager.acceptsInput else {
            reply.complete(.failure(ModoraError.injectionEnded))
            return
        }
        if sourceGroup == nil, page == nil, OperationOrigin.current == nil,
            EventExecution.current == nil,
            !(route is any ResultRoute), !(route is any ActionRoute),
            let item = route as? any CoalescingRoute
        {
            let pool = manager.sharedNavigation as? NavigationPool ?? NavigationPool()
            manager.sharedNavigation = pool
            stop = pool.join(item, manager, reply)
            return
        }
        stop = manager.scheduler.submitRoute(
            route,
            to: manager,
            page: page,
            sourceGroup: sourceGroup
        ) {
            [reply] result in
            reply.complete(result)
        }
    }
    public var isFinished: Bool { reply.outcome != nil }
    public func cancel() { stop?() }

    public func value() async throws -> UUID {
        if let outcome = reply.outcome { return try outcome.get() }
        guard let manager else { throw CancellationError() }
        let end = try ServiceResolution.beginWait(for: manager, type: NavigationRequest.self)
        defer { end?() }
        return try await withTaskCancellationHandler(
            operation: {
                if Task.isCancelled { cancel() }
                return try await reply.read()
            },
            onCancel: {
                Task { @MainActor in self.cancel() }
            }
        )
    }
}

public extension ModoraManager {
    func submit(_ route: any ModuleRoute) -> NavigationRequest {
        NavigationRequest(self, route: route)
    }

    func openAndWait(_ route: any ModuleRoute) async throws -> UUID {
        try Task.checkCancellation()
        let request = submit(route)
        do { return try await request.value() } catch {
            request.cancel()
            throw error
        }
    }

    /// 提交与交互分两段等待。用户选择期间不持有事务、队列消费权或页面对象。
    func present<R: ResultRoute>(_ route: R) async throws -> R.Result {
        try Task.checkCancellation()
        let interaction = Interaction<R>()
        let request = NavigationRequest(self, route: route, page: interaction)
        do { _ = try await request.value() } catch {
            request.cancel()
            throw error
        }
        return try await withTaskCancellationHandler(
            operation: {
                try await interaction.reply.read()
            },
            onCancel: {
                Task { @MainActor in interaction.cancel() }
            }
        )
    }
}

public extension ModuleRouter {
    /// 只有发起交互的当前页可以提交结果。是否返回上一页由宿主决定。
    @discardableResult
    func finish<R: ResultRoute>(_ type: R.Type, returning value: R.Result) -> Bool {
        guard let manager, manager.acceptsInput, manager.contextGeneration == generation,
            manager.presentation?.token == token,
            let state = manager.pageCompletion as? Interaction<R>,
            state.reply.outcome == nil
        else { return false }
        manager.pageCompletion = nil
        state.reply.complete(.success(value))
        return true
    }

    func cancelResult() {
        guard let manager, manager.acceptsInput, manager.contextGeneration == generation,
            manager.presentation?.token == token
        else { return }
        manager.pageCompletion?.cancel()
        manager.pageCompletion = nil
    }
}
