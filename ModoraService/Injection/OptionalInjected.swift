import ModoraCore
import Foundation

/// 未注册、失效或解析失败时返回 nil；需要诊断具体原因时使用属性投影。
@propertyWrapper
@MainActor
public final class OptionalInjected<Value> {
    private var binding = InjectionBinding<Value>()
    public var wrappedValue: Value? {
        try? value()
    }
    public var projectedValue: OptionalInjected<Value> { self }

    /// 区分未注册的可选服务和已经失效的绑定。
    public func value() throws -> Value? {
        if let origin = binding.origin { return try origin.resolve(Value.self, optional: true) }
        return try binding.read()
    }

    public init() {
        if let context = InjectionContext.constructingContext {
            context.bindNow(bind)
            return
        }
        binding.origin = ServiceAccessContext.source
        binding.origin?.register(Value.self, optional: true)
    }

    public func bind(to context: InjectionContext) throws {
        guard try binding.begin(context) else { return }
        do {
            // 业务工厂可能递归读取本属性。先结束 begin 的独占写入，再调用外部代码。
            guard let contains = context.contains else { throw ModoraError.injectionEnded }
            let value = contains(Value.self) ? try context.injectedValue(Value.self) : nil
            try context.onInvalidate { [weak self] in self?.invalidate() }
            binding.commit(value, in: context)
        } catch {
            invalidate()
            throw error
        }
    }

    private func invalidate() {
        let retired = binding.invalidate()
        withExtendedLifetime(retired) {}
    }
}
