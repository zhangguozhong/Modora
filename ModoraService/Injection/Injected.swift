import ModoraCore
import Foundation

/// 必选依赖。普通对象首次读取时同步解析；模块和路由构造事务保留原有依赖准备顺序。
/// 不要在 init 中访问。跨越 await 或页面退出边界时，使用 try $service.value() 检查有效性。
@propertyWrapper
@MainActor
public final class Injected<Value> {
    private var binding = InjectionBinding<Value>()

    public init() {
        if let context = InjectionContext.constructingContext {
            context.bindNow(bind)
            return
        }
        binding.origin = ServiceAccessContext.source
        binding.origin?.register(Value.self)
    }

    @inline(__always)
    public var wrappedValue: Value {
        do {
            return try value()
        } catch {
            Self.reportFailure(error)
        }
    }

    /// 仅在必选属性读取失败时生成诊断。工厂可能抛出包含路径、URL 或令牌的业务错误，
    /// 这里使用固定分类，绝不拼接底层描述。投影属性仍原样抛出错误，供业务自行恢复。
    @inline(never)
    private static func reportFailure(_ error: Error) -> Never {
        let reason: String
        switch error {
        case ModoraError.missingService: reason = "missingService"
        case ModoraError.duplicateService: reason = "duplicateService"
        case ModoraError.circularDependency: reason = "circularDependency"
        case ModoraError.incompatibleServiceConfiguration:
            reason = "incompatibleServiceConfiguration"
        case ModoraError.invalidService: reason = "invalidService"
        case ModoraError.lifetimeMismatch: reason = "lifetimeMismatch"
        case ModoraError.injectionEnded: reason = "injectionEnded"
        case ModoraError.serviceInitializing: reason = "serviceInitializing"
        case ModoraError.moduleDisabled: reason = "moduleDisabled"
        case ModoraError.alreadyBound: reason = "alreadyBound"
        case is CancellationError: reason = "cancelled"
        default: reason = "resolutionFailed"
        }
        fatalError(
            "@Injected<\(String(describing: Value.self))> [\(reason)]，可恢复的读取请用 try $属性.value()"
        )
    }

    public var projectedValue: Injected<Value> {
        self
    }

    public func value() throws -> Value {
        if let origin = binding.origin, let value = try origin.resolve(Value.self) { return value }
        guard let value = try binding.read() else { throw ModoraError.injectionEnded }
        return value
    }

    public func bind(to context: InjectionContext) throws {
        guard try binding.begin(context) else { return }
        do {
            // 业务工厂可能递归读取本属性。先结束 begin 的独占写入，再调用外部代码。
            let value = try context.injectedValue(Value.self)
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
