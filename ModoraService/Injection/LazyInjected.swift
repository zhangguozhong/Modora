import ModoraCore
import Foundation

/// 首次 get() 才向原窗口提交服务解析。多个调用者共用一次加载，失败后允许重试。
@propertyWrapper
@MainActor
public final class LazyInjected<Value> {
    private var cached: Value?
    // 加载与缓存均在主执行器完成，避免旧编译器要求业务服务跨隔离域传递。
    private var load: (@MainActor (LazyDemand) async throws -> Value)?
    private var pending: LazyDemand?
    private weak var manager: ModoraManager?
    private weak var recipient: AnyObject?
    private var lease: ScopeLease?
    private var binding = UUID()
    private var listeners: [UUID: CheckedContinuation<Void, Error>] = [:]

    public init(_ type: Value.Type) {}

    public var wrappedValue: LazyInjected<Value> {
        self
    }

    public func bind(to context: InjectionContext) throws {
        guard load == nil else {
            throw ModoraError.alreadyBound(Value.self)
        }
        guard let epoch = context.bindingGeneration, let host = context.manager else {
            throw ModoraError.injectionEnded
        }
        manager = context.manager
        recipient = context.recipient
        context.hasDeferredBinding = true
        let page = context.bindingScope
        let isPage = page != nil
        let owner = context.bindingOwner
        // 窗口与作用域均弱持有。跨登录存活的应用级模块由实例凭据判断有效性。
        load = { [weak host, weak page] demand in
            guard let host, !isPage || (page != nil && host.contextGeneration == epoch) else {
                throw ModoraError.injectionEnded
            }
            guard
                let value = try await DeferredServiceResolver.request(
                    in: host,
                    Value.self,
                    owner: owner,
                    page: page,
                    demand: demand,
                    accepts: {
                        $0 is Value
                    }
                ) as? Value
            else {
                throw ModoraError.invalidService(Value.self)
            }
            return value
        }
        lease = context.lease
        try context.onInvalidate { [weak self] in
            guard let self else {
                return
            }
            self.binding = UUID()
            self.pending?.transaction?.cancel()
            self.finish(.failure(ModoraError.injectionEnded))
            self.lease = nil
            self.load = nil
            self.cached = nil
        }
    }

    /// 先摘除等待者，再恢复 continuation。旧请求结束时不能清理已经开始的下一次加载。
    private func finish(_ result: Result<Void, Error>) {
        let current = listeners
        listeners.removeAll()
        pending?.waiters.removeAll()
        pending = nil
        for continuation in current.values {
            continuation.resume(with: result)
        }
    }

    private func cancel(_ id: UUID) {
        guard let continuation = listeners.removeValue(forKey: id) else {
            return
        }
        pending?.remove(id)
        if listeners.isEmpty {
            pending = nil
        }
        continuation.resume(throwing: CancellationError())
    }

    public func get() async throws -> Value {
        try Task.checkCancellation()
        guard let manager, manager.acceptsInput else {
            throw ModoraError.injectionEnded
        }
        if let cached {
            return cached
        }
        guard let load else {
            throw ModoraError.injectionEnded
        }
        let endWait = try ServiceResolution.beginWait(for: manager, type: Value.self)
        defer {
            endWait?()
        }
        let id = UUID()
        let key = binding
        let source = OperationOrigin.current
        let event = EventExecution.current
        let cancellation = OperationCancellation()
        // 同一属性可能服务于多个窗口。撤销时只移除这一位，最后一位离开才取消共享事务。
        if let source, source.manager !== manager {
            source.observe(id) { [weak self] in
                self?.cancel(id)
            }
        }
        event?.cancellationObservers[id] = { [weak self] in
            self?.cancel(id)
        }
        defer {
            if let source, source.manager !== manager {
                source.observe(id, nil)
            }
            event?.cancellationObservers[id] = nil
        }
        try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, Error>) in
                    listeners[id] = continuation
                    let demand = pending ?? LazyDemand()
                    demand.waiters[id] = LazyDemand.Waiter(
                        cancellation: cancellation,
                        origin: source
                    )
                    guard pending == nil else {
                        return
                    }
                    pending = demand
                    demand.recipient = recipient
                    Task { @MainActor [weak self] in
                        // 权限由所有仍在等待的调用者共同决定。事件撤销同步移除相应等待者。
                        do {
                            let result = try await EventExecution.$current.withValue(nil) {
                                try await OperationOrigin.$current.withValue(nil) {
                                    try await load(demand)
                                }
                            }
                            guard let self, self.pending === demand else {
                                return
                            }
                            if demand.active {
                                self.cached = result
                            }
                            self.finish(.success(()))
                        } catch {
                            guard let self, self.pending === demand else {
                                return
                            }
                            self.finish(.failure(error))
                        }
                    }
                }
            },
            onCancel: { [weak self] in
                cancellation.cancel()
                Task { @MainActor in
                    self?.cancel(id)
                }
            }
        )
        try Task.checkCancellation()
        guard binding == key, source?.revoked != true, event?.valid != false, let cached else {
            throw ModoraError.injectionEnded
        }
        return cached
    }
}
