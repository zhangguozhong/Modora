import ModoraCore
import Foundation

/// 必选依赖。模块在 inject 前、页面在交给导航器前完成解析，缺少服务会让本次激活失败。
/// 不要在 init 中访问。跨越 await 或页面退出边界时，使用 try $service.value() 检查有效性。
@propertyWrapper
@MainActor
public final class Injected<Value> {
    @usableFromInline
    internal var storage: Value?

    public init() {}

    @inlinable
    @inline(__always)
    public var wrappedValue: Value {
        guard let storage else {
            preconditionFailure("请在注入完成后、所属作用域结束前读取服务，异步回调请使用 $属性.value()")
        }
        return storage
    }

    public var projectedValue: Injected<Value> {
        self
    }

    public func value() throws -> Value {
        guard let storage else {
            throw ModoraError.injectionEnded
        }
        return storage
    }

    /// 只存储解析结果，不持有解析器。清理动作弱引用包装器，避免反向持有页面。
    private var lease: ScopeLease?

    public func bind(to context: InjectionContext) throws {
        guard storage == nil else {
            throw ModoraError.alreadyBound(Value.self)
        }
        storage = try context.injectedValue(Value.self)
        lease = context.lease
        try context.onInvalidate { [weak self] in
            self?.lease = nil
            self?.storage = nil
        }
    }
}
