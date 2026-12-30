import ModoraCore
import Foundation

/// 未注册、失效或解析失败时返回 nil；需要诊断具体原因时使用属性投影。
@propertyWrapper
@MainActor
public final class OptionalInjected<Value> {
    private var storage: Value?
    public var wrappedValue: Value? {
        if let ready {
            return try? ready.resolve(Value.self, optional: true)
        }
        guard ReadyInjection.permitsRead(from: manager), lease?.permitsRead != false else {
            return nil
        }
        return storage
    }
    public var projectedValue: OptionalInjected<Value> { self }

    /// 区分未注册的可选服务和已经失效的绑定。
    public func value() throws -> Value? {
        if let ready { return try ready.resolve(Value.self, optional: true) }
        guard ReadyInjection.permitsRead(from: manager), state == .bound,
            lease?.permitsRead != false
        else { throw ModoraError.injectionEnded }
        return wrappedValue
    }

    // 同一上下文内，自动装配之后的旧钩子只确认一次绑定。弱引用不会延长事务寿命。
    private weak var bindingContext: InjectionContext?
    private weak var manager: ModoraManager?
    private var state = BindingState.unbound
    private var ready: ReadyInjection?
    public init() {
        if let context = InjectionContext.constructingContext {
            context.bindNow(bind)
            return
        }
        ready = ReadyInjection.source
        ready?.register(Value.self, optional: true)
    }

    private var lease: ScopeLease?

    public func bind(to context: InjectionContext) throws {
        // 已明确归属于同步窗口的对象不能被另一事务重新接管。
        if bindingContext === context, state == .bound, context.lookup != nil { return }
        guard ready?.permitsExplicitBinding(to: context) != false else {
            throw ModoraError.alreadyBound(Value.self)
        }
        ready = nil
        try state.begin(Value.self)
        defer {
            if state == .resolving { state = .invalidated }
        }
        guard let contains = context.contains else {
            throw ModoraError.injectionEnded
        }
        if contains(Value.self) {
            storage = try context.injectedValue(Value.self)
        }
        lease = context.lease
        try context.onInvalidate { [weak self] in
            self?.state = .invalidated
            self?.lease = nil
            self?.storage = nil
        }
        bindingContext = context
        manager = context.manager
        state = .bound
    }
}
