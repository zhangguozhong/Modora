import ModoraCore

/// 同步属性共享的绑定凭据，按值保存在包装器中，不为每个属性额外创建引用对象。
/// 上下文和管理器只作身份检查，包装器不能延长事务或窗口的生命期。
@MainActor
struct InjectionBinding<Value> {
    private weak var context: InjectionContext?
    private weak var manager: ModoraManager?
    private var state = InjectionBindingState.unbound
    private var lease: ScopeLease?
    var origin: ServiceAccessContext?
    private var storage: Value?

    func read() throws -> Value? {
        guard state == .bound, ServiceAccessContext.permitsRead(from: manager),
            lease?.permitsRead != false
        else { throw ModoraError.injectionEnded }
        return storage
    }

    /// 同一构建事务可再次确认手写绑定，不允许其他事务接管已选择的窗口。
    mutating func begin(_ target: InjectionContext) throws -> Bool {
        if context === target, state == .bound, target.lookup != nil { return false }
        guard origin?.permitsExplicitBinding(to: target) != false else {
            throw ModoraError.alreadyBound(Value.self)
        }
        origin = nil
        try state.begin(Value.self)
        return true
    }

    /// 只有工厂与失效回调登记均成功后才发布值，避免失败的绑定泄漏服务。
    mutating func commit(_ value: Value?, in target: InjectionContext) {
        context = target
        manager = target.manager
        storage = value
        lease = target.lease
        state = .bound
    }

    /// 先撤权再移交强引用。瞬态服务可能在最后一次释放时同步回读包装器，
    /// 必须等调用方结束对整个 binding 的独占写入后才能执行服务析构。
    mutating func invalidate() -> (Value?, ScopeLease?) {
        let retired = (storage, lease)
        state = .invalidated
        lease = nil
        storage = nil
        return retired
    }
}
