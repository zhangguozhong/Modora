import Foundation

/// 首次 get() 才向原窗口提交服务解析。调用者共享同一任务，失败后允许重试。
/// 通过显式异步入口保留 prepare 抛错及取消语义，禁止在同步 getter 内阻塞主线程。
@propertyWrapper
@MainActor
public final class LazyInjected<Value> {
    private var cached: Value?
    private var load: (() async throws -> Value)?
    private var pending: Task<Void, Error>?
    private var binding = UUID()

    public init(_ type: Value.Type) {}

    public var wrappedValue: LazyInjected<Value> {
        self
    }

    private var lease: RouteLease?

    public func bind(to context: InjectionContext) throws {
        guard load == nil else {
            throw ModoraError.alreadyBound(Value.self)
        }
        guard let deferred = context.deferred else {
            throw ModoraError.injectionEnded
        }
        load = {
            guard
                let result = try await deferred(
                    Value.self,
                    {
                        $0 is Value
                    }
                ) as? Value
            else {
                throw ModoraError.invalidService(Value.self)
            }
            return result
        }
        lease = context.lease
        try context.onInvalidate { [weak self] in
            self?.lease = nil
            self?.binding = UUID()
            self?.pending?.cancel()
            self?.pending = nil
            self?.load = nil
            self?.cached = nil
        }
    }

    public func get() async throws -> Value {
        try Task.checkCancellation()
        if let cached {
            return cached
        }
        guard let load else {
            throw ModoraError.injectionEnded
        }
        // 在 prepare 内等待同一个串行队列会造成自锁；这种依赖应改用必选注入。
        guard !ServiceResolution.isPreparing else {
            throw ModoraError.serviceInitializing(Value.self)
        }
        let key = binding
        let task =
            pending
            ?? Task { @MainActor [weak self] in
                defer {
                    if self?.binding == key {
                        self?.pending = nil
                    }
                }
                try Task.checkCancellation()
                let result = try await load()
                guard self?.binding == key else {
                    throw ModoraError.injectionEnded
                }
                self?.cached = result
            }
        pending = task
        try await task.value
        try Task.checkCancellation()
        guard binding == key, let cached else {
            throw ModoraError.injectionEnded
        }
        return cached
    }
}
