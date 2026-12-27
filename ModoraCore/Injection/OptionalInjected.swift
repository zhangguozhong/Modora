import Foundation

/// 仅在没有注册对应协议时返回 nil。重复声明、类型错误和提供者自身的注入失败仍然向上传播。
@propertyWrapper
@MainActor
public final class OptionalInjected<Value> {
    public private(set) var wrappedValue: Value?
    private var bound = false

    public init() {}

    private var lease: RouteLease?

    public func bind(to context: InjectionContext) throws {
        guard !bound else {
            throw ModoraError.alreadyBound(Value.self)
        }
        guard let contains = context.contains else {
            throw ModoraError.injectionEnded
        }
        if contains(Value.self) || (Value.self == ModuleRouter.self && context.router != nil) {
            wrappedValue = try context.injectedValue(Value.self)
        }
        bound = true
        lease = context.lease
        try context.onInvalidate { [weak self] in
            self?.lease = nil
            self?.wrappedValue = nil
            self?.bound = false
        }
    }
}
