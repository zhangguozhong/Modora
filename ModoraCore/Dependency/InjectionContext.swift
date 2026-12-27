import Foundation

/// 仅允许在注入期间请求服务，避免依赖逃逸到未跟踪的运行阶段。
@MainActor
public final class InjectionContext {
    var lookup: ((Any.Type) throws -> Any)?
    var cleanup: ModuleCleanupActions?

    /// 在注入期间登记同步清理动作。失败回滚或销毁时按登记的逆序执行。
    public func onRelease(_ action: @escaping @MainActor () -> Void) throws {
        guard lookup != nil else {
            throw ModoraError.injectionEnded
        }
        // 大多数模块只有依赖解析，首次登记清理动作时再分配资源袋。
        if cleanup == nil {
            cleanup = ModuleCleanupActions()
        }
        cleanup?.actions.append(action)
    }

    /// 将任务取消操作绑定到模块。任务内部仍需主动检查取消状态。
    public func track<Value, Failure>(_ task: Task<Value, Failure>) throws {
        try onRelease {
            task.cancel()
        }
    }

    /// 按请求的精确类型解析服务。注入结束后再次调用会抛错，不能把解析器保存到页面中。
    public func resolve<T>(_ type: T.Type) throws -> T {
        guard let lookup else {
            throw ModoraError.injectionEnded
        }
        guard let value = try lookup(type) as? T else {
            throw ModoraError.invalidService(type)
        }
        return value
    }
}
