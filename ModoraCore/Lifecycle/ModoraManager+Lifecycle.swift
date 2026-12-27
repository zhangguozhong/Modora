import Foundation

extension ModoraManager {
    /// 创建事件额外返回创建回调结束的时间点，避免其他高频生命周期事件也读取时钟。
    @discardableResult
    func dispatchLifecycleEvent(_ event: ModuleLifecycleEvent, to item: ModuleDescriptor) -> UInt64?
    {
        guard let instance = instances[item.id] else {
            return nil
        }
        return withModuleCallback(item.id) {
            var created: UInt64?
            switch event {
            case .create:
                // 创建、同步和事件回调都可以同步切换会话。旧代次不能继续向后分发。
                let operation = currentOperation
                instance.moduleDidCreate()
                created = DispatchTime.now().uptimeNanoseconds
                guard operation?.isCurrent(in: self) != false else {
                    return nil
                }
                instance.synchronizeLifecycle(lifecycle.snapshot)
                guard operation?.isCurrent(in: self) != false else {
                    return nil
                }
            case .destroy: instance.moduleWillDestroy()
            case .enter: (instance as? SubApplicationLifecycle)?.subAppDidEnter()
            case .exit: (instance as? SubApplicationLifecycle)?.subAppDidExit()
            case .foreground, .background: break
            }
            let detail = instance.handle(event)
            appendLog(for: item, message: event.rawValue + (detail.isEmpty ? "" : " · " + detail))
            return created
        }
    }

    /// 只预热一次性策略，已禁用的模块必须显式启用后才能再次启动。
    func prewarm(_ policy: ModuleLaunchPolicy) {
        for item in activationCandidates
        where item.type.launchPolicy == policy && !disabledModuleIDs.contains(item.id) {
            enqueue(.prewarm(item))
        }
    }

    func receive(_ change: LifecycleChange) {
        enqueue(.lifecycle(change, contextGeneration))
    }

    public func connect(_ scene: SceneContext) {
        guard requestedSceneContext != scene else {
            return
        }
        attachScene(scene)
    }

    /// 适配器在实际建立新连接时使用。相同系统会话重连也必须传入新建的上下文。
    /// 普通 connect 仍按会话标识去重，重复通知不会销毁当前页面。
    public func attachScene(_ scene: SceneContext) {
        guard acceptsInput, !isCurrentScene(scene) else {
            return
        }
        let replacing = requestedSceneContext != nil
        lifecycle.requested = .connected(scene)
        lifecycle.requestedPhase = .unattached
        if replacing {
            invalidateOutstanding(.lifecycle(.connect(scene), contextGeneration))
        } else {
            receive(.connect(scene))
        }
    }

    public func transition(to state: SceneActivationState) {
        guard acceptsInput else {
            return
        }
        guard lifecycle.requested.state.isConnected,
            lifecycle.requestedPhase != state || state == .unattached
        else {
            return
        }
        lifecycle.requestedPhase = state
        // 异步准备会让出主执行器。先撤销尚未提交的展示，不能等待排在其后的阶段命令。
        if !permitsNavigation(lifecycle.requested, state), let transaction = currentOperation,
            case .present = transaction.intent, !transaction.hasCommittedPresentation
        {
            if !transaction.isCancelled, let request = executingNavigation {
                deferNavigation(request)
            }
            transaction.cancel()
        }
        if state == .unattached {
            lifecycle.requested = .disconnected
            invalidateOutstanding(.lifecycle(.phase(state), contextGeneration))
        } else {
            scheduler.submit(.lifecycle(.phase(state), contextGeneration), to: self)
        }
    }

    public func disconnect() {
        transition(to: .unattached)
    }

    func notifyTermination() {
        for item in storage.creationOrder.reversed() {
            withModuleCallback(item.id) {
                (instances[item.id] as? ApplicationLifecycle)?.applicationWillTerminate()
            }
        }
    }

    /// 适配层必须保存 connect 时的原始值。相同会话标识的新对象不能代替原连接。
    public func isCurrentScene(_ scene: SceneContext) -> Bool {
        requestedSceneContext?.attachment === scene.attachment
    }

    /// SwiftUI 根视图销毁时，按最近一次提交的连接意图判断归属。
    /// 无须先等待 prepare 完成，旧视图的迟到清理也不会断开新连接。
    public func disconnect(ifCurrent scene: SceneContext) {
        guard isCurrentScene(scene) else {
            return
        }
        disconnect()
    }

    /// 在同一条命令中完成预热，避免连接后立刻断开时遗留启动命令重新创建实例。
    func prewarmScene(_ policy: ModuleLaunchPolicy, generation: UUID) async {
        guard generation == contextGeneration else {
            return
        }
        for item in activationCandidates
        where item.type.launchPolicy == policy && !disabledModuleIDs.contains(item.id) {
            guard generation == contextGeneration else {
                return
            }
            await activate(item, intent: .prewarm)
        }
    }

    func apply(_ change: LifecycleChange, generation: UUID) async {
        switch change {
        case .launched:
            guard !lifecycle.hasLaunched else {
                return
            }
            lifecycle.hasLaunched = true
            for item in storage.creationOrder {
                withModuleCallback(item.id) {
                    (instances[item.id] as? ApplicationLifecycle)?.applicationDidFinishLaunching()
                }
            }
        case .protectedData(let available):
            lifecycle.protectedData = available
            for item in storage.creationOrder {
                withModuleCallback(item.id) {
                    (instances[item.id] as? ProtectedDataHandling)?
                        .protectedDataAvailabilityChanged(
                            available
                        )
                }
            }
        case .timeChanged:
            for item in storage.creationOrder {
                withModuleCallback(item.id) {
                    (instances[item.id] as? SignificantTimeChangeHandling)?
                        .significantTimeDidChange()
                }
            }
        case .connect(let scene):
            guard lifecycle.scene?.attachment !== scene.attachment else {
                return
            }
            if lifecycle.scene != nil {
                await SceneOrigin.$current.withValue(SceneOrigin(self, generation: nil)) {
                    await apply(.phase(.unattached), generation: generation)
                }
            }
            lifecycle.binding = .connected(scene)
            for item in storage.creationOrder {
                withModuleCallback(item.id) {
                    (instances[item.id] as? SceneLifecycle)?.sceneDidConnect(scene)
                }
            }
            await prewarmScene(.sceneConnection, generation: generation)
        case .phase(let next):
            guard lifecycle.scene != nil else {
                return
            }
            let old = lifecycle.phase
            guard old != next || next == .unattached else {
                return
            }
            lifecycle.phase = next
            if next == .unattached {
                lifecycle.binding = .disconnected
                lifecycle.hasActivated = false
            }
            if old == .foregroundActive {
                for item in storage.creationOrder.reversed() {
                    withModuleCallback(item.id) {
                        (instances[item.id] as? SceneLifecycle)?.sceneWillResignActive()
                    }
                }
            }
            if next == .unattached {
                for item in storage.creationOrder.reversed() {
                    withModuleCallback(item.id) {
                        (instances[item.id] as? SceneLifecycle)?.sceneDidDisconnect()
                    }
                }
                // 清理先于模块销毁，确保回调仍能使用当前窗口的服务。直接替换场景也经过此处。
                if !routeScopes.isEmpty {
                    releaseResolvedScopes()
                }
                if let item = standalonePresentation {
                    exitModule(item)
                }
                // 断开只释放当前窗口的运行资源，持久化恢复数据由宿主在丢弃会话时处理。
                if !storage.creationOrder.isEmpty {
                    releaseBatch(dependencies.graph.releaseOrder(storage.creationOrder))
                }
                serviceContainer = ServiceContainer()
                history.removeAll()
                if canGoBack {
                    canGoBack = false
                }
            } else if next == .background {
                for item in storage.creationOrder.reversed() {
                    withModuleCallback(item.id) {
                        (instances[item.id] as? SceneLifecycle)?.sceneDidEnterBackground()
                    }
                    dispatchLifecycleEvent(.background, to: item)
                }
            } else {
                if !old.isForeground {
                    for item in storage.creationOrder {
                        withModuleCallback(item.id) {
                            (instances[item.id] as? SceneLifecycle)?.sceneWillEnterForeground()
                        }
                        dispatchLifecycleEvent(.foreground, to: item)
                    }
                }
                if next == .foregroundActive {
                    for item in storage.creationOrder {
                        withModuleCallback(item.id) {
                            (instances[item.id] as? SceneLifecycle)?.sceneDidBecomeActive()
                        }
                    }
                    if !lifecycle.hasActivated {
                        lifecycle.hasActivated = true
                        await prewarmScene(.firstActivation, generation: generation)
                    }
                    // 在当前激活命令末尾恢复，避免旧请求排在后续的新点击之后。
                    if canNavigate, let pending = pendingNavigation {
                        pendingNavigation = nil
                        scheduler.resumeNavigation(pending)
                    }
                }
            }
        }
    }
}
