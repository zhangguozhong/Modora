import Foundation

extension ModoraManager {
    func dispatchLifecycleEvent(_ event: ModuleLifecycleEvent, to item: ModuleDescriptor) {
        guard let instance = instances[item.id] else {
            return
        }
        switch event {
        case .create:
            instance.moduleDidCreate()
            instance.synchronizeLifecycle(lifecycle.snapshot)
        case .destroy: instance.moduleWillDestroy()
        case .enter: (instance as? SubApplicationLifecycle)?.subAppDidEnter()
        case .exit: (instance as? SubApplicationLifecycle)?.subAppDidExit()
        case .foreground, .background: break
        }
        let detail = instance.handle(event)
        appendLog(for: item, message: event.rawValue + (detail.isEmpty ? "" : " · " + detail))
    }

    /// 只预热一次性策略，已禁用的模块必须显式启用后才能再次启动。
    func prewarm(_ policy: ModuleLaunchPolicy) {
        for item in modules
        where !disabledModuleIDs.contains(item.id) && item.type.launchPolicy == policy {
            enqueue(.prewarm(item))
        }
    }

    func receive(_ change: LifecycleChange) {
        enqueue(.lifecycle(change, contextGeneration))
    }

    public func connect(_ scene: SceneContext) {
        guard EventExecution.current?.valid != false, requestedSceneContext != scene else {
            return
        }
        let replacing = requestedSceneContext != nil
        requestedSceneContext = scene
        if replacing {
            invalidateOutstanding(.lifecycle(.connect(scene), contextGeneration))
        } else {
            receive(.connect(scene))
        }
    }

    public func transition(to state: SceneActivationState) {
        guard EventExecution.current?.valid != false else {
            return
        }
        if state == .unattached {
            guard requestedSceneContext != nil else {
                return
            }
            requestedSceneContext = nil
            invalidateOutstanding(.lifecycle(.phase(state), contextGeneration))
        } else {
            receive(.phase(state))
        }
    }

    public func disconnect() {
        transition(to: .unattached)
    }

    func notifyTermination() {
        for item in storage.creationOrder.reversed() {
            (instances[item.id] as? ApplicationLifecycle)?.applicationWillTerminate()
        }
    }

    /// SwiftUI 根视图销毁时，按最近一次提交的连接意图判断归属。
    /// 无须先等待 prepare 完成，旧视图的迟到清理也不会断开新连接。
    public func disconnect(ifCurrent scene: SceneContext) {
        guard requestedSceneContext == scene else {
            return
        }
        disconnect()
    }

    /// 在同一条命令中完成预热，避免连接后立刻断开时遗留启动命令重新创建实例。
    func prewarmScene(_ policy: ModuleLaunchPolicy, generation: UUID) async {
        guard generation == contextGeneration else {
            return
        }
        for item in modules
        where !disabledModuleIDs.contains(item.id) && item.type.launchPolicy == policy {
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
                (instances[item.id] as? ApplicationLifecycle)?.applicationDidFinishLaunching()
            }
        case .protectedData(let available):
            lifecycle.protectedData = available
            for item in storage.creationOrder {
                (instances[item.id] as? ProtectedDataHandling)?.protectedDataAvailabilityChanged(
                    available
                )
            }
        case .timeChanged:
            for item in storage.creationOrder {
                (instances[item.id] as? SignificantTimeChangeHandling)?.significantTimeDidChange()
            }
        case .connect(let scene):
            guard lifecycle.scene != scene else {
                return
            }
            if lifecycle.scene != nil {
                await apply(.phase(.unattached), generation: generation)
            }
            isDisconnected = false
            lifecycle.scene = scene
            for item in storage.creationOrder {
                (instances[item.id] as? SceneLifecycle)?.sceneDidConnect(scene)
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
            if old == .foregroundActive {
                for item in storage.creationOrder.reversed() {
                    (instances[item.id] as? SceneLifecycle)?.sceneWillResignActive()
                }
            }
            if next == .unattached {
                for item in storage.creationOrder.reversed() {
                    (instances[item.id] as? SceneLifecycle)?.sceneDidDisconnect()
                }
                isDisconnected = true
                lifecycle.scene = nil
                lifecycle.hasActivated = false
                lifecycle.isForeground = false
                // 清理先于模块销毁，确保回调仍能使用当前窗口的服务。直接替换场景也经过此处。
                releaseResolvedScopes()
                // 断开只释放当前窗口的运行资源，持久化恢复数据由宿主在丢弃会话时处理。
                for item in dependencies.graph.releaseOrder(storage.creationOrder) {
                    releaseModuleInstance(item)
                }
                serviceContainer = ServiceContainer()
                history.removeAll()
                canGoBack = false
            } else if next == .background {
                lifecycle.isForeground = false
                for item in storage.creationOrder.reversed() {
                    (instances[item.id] as? SceneLifecycle)?.sceneDidEnterBackground()
                    dispatchLifecycleEvent(.background, to: item)
                }
            } else {
                if !lifecycle.isForeground {
                    lifecycle.isForeground = true
                    for item in storage.creationOrder {
                        (instances[item.id] as? SceneLifecycle)?.sceneWillEnterForeground()
                        dispatchLifecycleEvent(.foreground, to: item)
                    }
                }
                if next == .foregroundActive {
                    for item in storage.creationOrder {
                        (instances[item.id] as? SceneLifecycle)?.sceneDidBecomeActive()
                    }
                    if !lifecycle.hasActivated {
                        lifecycle.hasActivated = true
                        await prewarmScene(.firstActivation, generation: generation)
                    }
                }
            }
        }
    }
}
