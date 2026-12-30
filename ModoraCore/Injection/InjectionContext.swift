import Foundation

/// 仅允许在注入期间请求服务，避免依赖逃逸到未跟踪的运行阶段。
@MainActor
public final class InjectionContext {
    /// 仅供旧模块、旧路由及 make 的同步构造入口。立即使用现有解析器，
    /// 不保存字段、对象列表或延后绑定动作。任务切换前必须恢复外层上下文。
    package static private(set) var constructingContext: InjectionContext?
    package var bindingFailure: Error?
    /// 仅记录同步事务是否实际发生包装器初始化。旧标记不再通过吞掉业务异常来实现兼容。
    private(set) var constructedBindings = false
    var acceptsLegacyMarker = false
    /// 路由中 context.make 返回的对象可能再次成为外层交付根。按引用身份去重手写钩子，
    /// 不保存属性或属性访问闭包。事务关闭后丢弃弱表。
    // 引用递归检查与已完成记录分开。钩子失败不能被当成一次成功的绑定。
    var bindingPath = Set<ObjectIdentifier>()
    var boundRecipients: NSHashTable<AnyObject>?

    package func constructing<T>(_ body: () throws -> T) rethrows -> T {
        let old = Self.constructingContext
        Self.constructingContext = self
        defer { Self.constructingContext = old }
        return try body()
    }
    /// 共享工厂与调用页面的生命周期不同，构造时不能沿用页面的注入事务。
    package static func withoutConstruction<T>(_ build: () throws -> T) rethrows -> T {
        let previous = constructingContext
        constructingContext = nil
        defer { constructingContext = previous }
        return try build()
    }

    package func bindNow(_ body: (InjectionContext) throws -> Void) {
        guard bindingFailure == nil else { return }
        Self.constructingContext = nil
        defer { Self.constructingContext = self }
        do {
            try body(self)
            constructedBindings = true
        } catch {
            bindingFailure = error
        }
    }
    package func checkedBuild<T>(_ body: () throws -> T) throws -> T {
        let output = try constructing(body)
        if let bindingFailure { throw bindingFailure }
        return output
    }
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
        boundRecipients = nil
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
