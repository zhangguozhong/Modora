import ModoraCore
import Foundation

/// 必选依赖。普通对象首次读取时同步解析；模块和路由构造事务保留原有依赖准备顺序。
/// 不要在 init 中访问。跨越 await 或页面退出边界时，使用 try $service.value() 检查有效性。
@propertyWrapper
@MainActor
public final class Injected<Value> {
    private var storage: Value?

    // 同一上下文内，自动装配之后的手写钩子只确认一次绑定。弱引用不会延长事务寿命。
    private weak var bindingContext: InjectionContext?
    private weak var manager: ModoraManager?
    private var state = BindingState.unbound
    private var origin: ServiceAccessContext?
    public init() {
        if let context = InjectionContext.constructingContext {
            context.bindNow(bind)
            return
        }
        origin = ServiceAccessContext.source
        origin?.register(Value.self)
    }

    @inline(__always)
    public var wrappedValue: Value {
        guard let storage = try? value() else {
            preconditionFailure("请在注入完成后、所属作用域结束前读取服务，异步回调请使用 $属性.value()")
        }
        return storage
    }

    public var projectedValue: Injected<Value> {
        self
    }

    public func value() throws -> Value {
        if let origin, let value = try origin.resolve(Value.self) { return value }
        guard ServiceAccessContext.permitsRead(from: manager), lease?.permitsRead != false,
            let storage
        else {
            throw ModoraError.injectionEnded
        }
        return storage
    }

    /// 只存储解析结果，不持有解析器。清理动作弱引用包装器，避免反向持有页面。
    private var lease: ScopeLease?

    public func bind(to context: InjectionContext) throws {
        // 已明确归属于同步窗口的对象不能被另一事务重新接管。
        if bindingContext === context, state == .bound, context.lookup != nil { return }
        guard origin?.permitsExplicitBinding(to: context) != false else {
            throw ModoraError.alreadyBound(Value.self)
        }
        origin = nil
        try state.begin(Value.self)
        defer {
            if state == .resolving { state = .invalidated }
        }
        storage = try context.injectedValue(Value.self)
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
