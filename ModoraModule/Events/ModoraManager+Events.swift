import ModoraCore
import Foundation

extension ModoraManager {
    /// 提交时只绑定当前连接代次和预算。处理者在命令出队时选择，从而看见前面已完成的启用和卸载。
    @discardableResult
    public func send(
        _ event: SystemEvent,
        timeout: TimeInterval? = nil,
        completion: @escaping (EventResult) -> Void = { _ in
        }
    ) -> UUID {
        submit(event, timeout: timeout, onStart: nil, completion: completion)
    }

    /// 记录提交者权限。处理者主动触发重置时，宿主回调不能继承已撤销的处理者权限。
    /// 嵌套事件仍恢复原提交任务的许可，不能借 completion 绕过旧会话限制。
    @discardableResult
    package func submit(
        _ event: SystemEvent,
        timeout: TimeInterval?,
        onStart: (() -> Void)?,
        completion: @escaping (EventResult) -> Void
    ) -> UUID {
        let caller = EventExecution.current
        let source = OperationOrigin.current
        guard acceptsInput else {
            completion(.cancelled)
            return UUID()
        }
        let delivery = EventDelivery(
            event,
            generation: contextGeneration,
            timeout: timeout ?? configuration.timeout.systemEvent
        ) {
            [weak self] identifier, result in
            source?.observe(identifier, nil)
            self?.events.pending[identifier] = nil
            if self?.currentOperation?.intent.preparingEventID == identifier {
                self?.currentOperation?.cancel()
            }
            if let self, self.needsReclamation {
                EventExecution.$current.withValue(nil) {
                    self.enqueue(.sweep(.routine))
                }
            }
            // 完成回调必须结算一次，但不得借用执行取消的任务权限重新启动业务。
            OperationOrigin.$current.withValue(source) {
                EventExecution.$current.withValue(caller) {
                    completion(result)
                }
            }
        }
        // 直接派生的跨窗口事件在来源失效时结算一次。通知接管候选者另按各自窗口恢复来源。
        if let source, source.manager !== self {
            source.observe(delivery.id) { [weak delivery] in
                delivery?.finish(.cancelled)
            }
        }
        delivery.onStart = onStart
        events.pending[delivery.id] = delivery
        delivery.arm()
        if delivery.active {
            enqueue(.event(delivery))
        }
        return delivery.id
    }

    public func cancelEvent(_ id: UUID) {
        guard acceptsInput else {
            return
        }
        events.pending[id]?.finish(.cancelled)
    }

    /// 仅在确需等待资源实际释放时调用。业务处理者内部不能等待自身退出。
    public func waitForCleanup() async {
        // 已撤权的旧任务可能正是清理池等待的对象，禁止反向等待自身。
        guard OperationOrigin.current?.revoked != true, EventExecution.current == nil else {
            return
        }
        await waitUntilIdle()
        await events.pool.waitForCleanup()
    }

    func deliver(_ request: EventDelivery) async {
        guard !isDisconnected, request.generation == contextGeneration else {
            request.finish(.cancelled)
            return
        }
        guard request.checkDeadline() else {
            return
        }
        let targets = events.targets(
            for: request.event,
            modules: modules,
            disabled: disabledModuleIDs
        )
        guard request.checkDeadline() else {
            return
        }
        guard !targets.isEmpty else {
            request.finish(.unhandled)
            return
        }
        guard request.event.broadcast || targets.count == 1 else {
            request.finish(.ambiguous)
            return
        }
        request.bind(targets, dispatcher: events)
        for item in targets where request.contains(item.id) {
            guard request.checkDeadline() else {
                return
            }
            if instances[item.id] == nil {
                await beginActivation(item, intent: .handleEvent(request.id))
            }
            guard request.contains(item.id), request.checkDeadline() else {
                continue
            }
            guard let handler = instances[item.id] as? any SystemEventHandling else {
                request.resolve(item.id, .failed)
                continue
            }
            guard events.pool.admits(item.id, limits: configuration.taskLimits) else {
                request.resolve(item.id, .failed)
                continue
            }
            request.run(item.id, handler: handler, pool: events.pool)
        }
    }
}

extension ModoraManager {
    /// 同一应用上下文内，通知点击统一从此入口转发。无稳定 ID 时不跨请求合并。
    public func receiveNotificationResponse(
        requestID: String,
        deliveredAt: Date,
        action: String,
        payload: [AnyHashable: Any],
        completion: @escaping (EventResult) -> Void = { _ in
        }
    ) {
        let event = SystemEvent.notificationResponse(action, payload)
        guard !requestID.isEmpty else {
            send(event, completion: completion)
            return
        }
        let identity = ResponseIdentity(request: requestID, delivered: deliveredAt, action: action)
        applicationContext.responses.deliver(
            identity,
            event: event,
            manager: self,
            completion: completion
        )
    }
}
