import ModoraCore

extension ModoraManager {
    /// 仅限制当前事务派生的调用。其他模块异步准备期间，用户仍可操作当前可见页面。
    private var acceptsCallbackInput: Bool {
        guard pendingNative == nil, acceptsInput, !disconnectRequested else { return false }
        if let origin = SceneOrigin.current, origin.owner != ObjectIdentifier(self) { return false }
        if let currentOperation,
            OperationOrigin.current?.belongs(to: currentOperation.origin) == true
        {
            return false
        }
        return true
    }

    /// 闭包随请求移交给页面，保留访问时暂停，不进入轻量历史或请求合并池。忽略句柄不会退订。
    /// 成功后调用 cancel() 仅停止回调。持有管理器的调用方应弱捕获自身。
    @discardableResult
    public func open<R: CallbackRoute>(_ route: R, callbacks: R.Callbacks) -> NavigationRequest {
        subscribe(route, callbacks: callbacks, source: nil)
    }

    fileprivate func subscribe<R: CallbackRoute>(
        _ route: R,
        callbacks: R.Callbacks,
        source: ModuleRouter?
    ) -> NavigationRequest {
        guard
            permitsHostAction
                || (source == nil && (navigator as? HostCheckpoint)?.nativeOrigin() != nil),
            acceptsCallbackInput
        else {
            return NavigationRequest(rejected: ModoraError.injectionEnded)
        }
        guard !(route is any ActionRoute) else {
            return NavigationRequest(rejected: RouteAccessError.incompatibleDecision)
        }
        return NavigationRequest(
            self,
            route: route,
            page: RouteSubscription<R>(callbacks),
            source: source
        )
    }

    fileprivate func permitsDelivery(_ router: ModuleRouter) -> Bool {
        acceptsCallbackInput && permitsHostAction && contextGeneration == router.generation
            && presentation?.token == router.token
    }
}

public extension ModuleRouter {
    /// 保留来源令牌直至执行，暂停恢复或排队期间旧页面被替换时，请求不能绕过来源校验。
    @discardableResult
    func open<R: CallbackRoute>(_ route: R, callbacks: R.Callbacks) -> NavigationRequest {
        guard let manager, manager.acceptsRouter(token, generation: generation) else {
            return NavigationRequest(rejected: ModoraError.injectionEnded)
        }
        return manager.subscribe(route, callbacks: callbacks, source: self)
    }

    /// 仅允许当前展示页发送。重复进入同一回调、未订阅、跨窗或已经失效时均返回 false。
    private func send<R: CallbackRoute>(
        _ route: R.Type,
        select: (R.Callbacks) -> (() -> Void)?
    ) -> Bool {
        guard let manager, manager.permitsDelivery(self),
            let subscription = manager.pageCompletion as? RouteSubscription<R>
        else { return false }
        func deliver() -> Bool {
            SceneOrigin.$current.withValue(SceneOrigin(manager, generation: generation)) {
                subscription.send(
                    token: token,
                    valid: {
                        manager.pageCompletion === subscription && manager.permitsDelivery(self)
                    },
                    select: select
                )
            }
        }
        // 两种模式都绑定事件来源，禁止迟到子任务重新获取当前路由器借用新页面权限。

        return PageActivation.$epoch.withValue(manager.pageTaskEpoch, operation: deliver)
    }

    /// 发送单个业务值。枚举关联值、可空值及协议对象也由编译器按路由契约检查。
    @discardableResult
    func emit<R: CallbackRoute, Value>(_ route: R.Type, value: Value) -> Bool
    where R.Callbacks == (Value) -> Void {
        send(route) { handler in { handler(value) } }
    }

    /// 发送无参数通知，例如列表刷新。
    @discardableResult
    func emit<R: CallbackRoute>(_ route: R.Type) -> Bool where R.Callbacks == () -> Void {
        send(route) { $0 }
    }

    /// 按具名成员发送一个业务值。只读取选中的成员，调用方可以省略不关心的回调。
    @discardableResult
    func emit<R: CallbackRoute, Value>(
        _ route: R.Type,
        callback: KeyPath<R.Callbacks, ((Value) -> Void)?>,
        value: Value
    ) -> Bool {
        send(route) { callbacks in
            guard let handler = callbacks[keyPath: callback] else { return nil }
            return { handler(value) }
        }
    }

    /// 按具名成员发送无参数通知。未配置该成员时不会触发其他回调。
    @discardableResult
    func emit<R: CallbackRoute>(
        _ route: R.Type,
        callback: KeyPath<R.Callbacks, (() -> Void)?>
    ) -> Bool {
        send(route) { $0[keyPath: callback] }
    }
}
