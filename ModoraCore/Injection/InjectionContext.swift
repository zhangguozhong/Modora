import Foundation

/// 仅允许在注入期间请求服务，避免依赖逃逸到未跟踪的运行阶段。
@MainActor
public final class InjectionContext {
    package var dependencies = Set<ObjectIdentifier>()
    // 页面通过工厂取得的模块级缓存与入口同寿命，不能在当前页退出时提前撤销依赖边。
    package var persistentProviders = Set<ObjectIdentifier>()
    /// 只有实际绑定延迟属性时，页面才需要在构造结束后继续识别根对象别名。
    package var hasDeferredBinding = false
    // 操作在服务准备完毕后同步执行，禁止临时启动需要异步准备的新模块。
    package var executingAction = false
    package var preparedValues: [ObjectIdentifier: Any]?
    package var router: ModuleRouter?
    package var lease: ScopeLease?
    // 仅独立解析追踪工厂返回的引用身份；共享缓存不能充当独占的 UI 根节点。
    package var sharedRoots: Set<ObjectIdentifier> = []
    package var cachedChildren: Set<ObjectIdentifier> = []
    package var lookup: ((Any.Type) throws -> Any)?
    package var cleanup: CleanupActions?
    package var contains: ((Any.Type) -> Bool)?
    package weak var manager: ModoraManager?
    /// 仅在自动注入调用栈内有效。嵌套绑定会保存并恢复父对象身份。
    package weak var recipient: AnyObject?

    package func injectedValue<T>(_ type: T.Type) throws -> T {
        let value = try resolve(type)
        if let recipient, value as AnyObject === recipient {
            throw ModoraError.circularDependency([Swift.type(of: recipient), type])
        }
        return value
    }
    package var bindingOwner: ModuleDescriptor?
    package weak var bindingScope: ResourceScope?
    package var bindingGeneration: UUID?

    /// 结束同步注入。异步服务只持有独立的弱引用入口，不能再次使用本次解析器。
    package func close() {
        preparedValues = nil
        lease = nil
        router = nil
        lookup = nil
        contains = nil
        bindingOwner = nil
        bindingScope = nil
        bindingGeneration = nil
        cleanup = nil
    }

    /// 自动绑定与手动清理分阶段释放，避免销毁回调读取已清空的服务。
    package func onInvalidate(_ action: @escaping @MainActor () -> Void) throws {
        guard lookup != nil else {
            throw ModoraError.injectionEnded
        }
        if cleanup == nil {
            cleanup = CleanupActions()
        }
        cleanup?.bindings.append(action)
    }

    /// 在注入期间登记同步清理动作。失败回滚或销毁时按登记的逆序执行。
    public func onRelease(_ action: @escaping @MainActor () -> Void) throws {
        guard lookup != nil else {
            throw ModoraError.injectionEnded
        }
        // 大多数模块只有依赖解析，首次登记清理动作时再分配资源袋。
        if cleanup == nil {
            cleanup = CleanupActions()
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
        // 页面路由器只在本次展示内有效，不能放入进程或窗口级缓存。
        if type == ModuleRouter.self, let router = router as? T {
            return router
        }
        guard let value = try lookup(type) as? T else {
            throw ModoraError.invalidService(type)
        }
        return value
    }
}
