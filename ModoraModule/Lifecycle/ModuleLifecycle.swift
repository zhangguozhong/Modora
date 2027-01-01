import Foundation
import ModoraCore

extension ModoraManager {
    /// 创建事件额外返回创建回调结束的时间点，避免其他高频生命周期事件也读取时钟。
    @discardableResult
    package func dispatchLifecycleEvent(
        _ event: ModuleLifecycleEvent,
        to item: ModuleDescriptor
    ) -> UInt64? {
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
            testSink?.record(event, item.name)
            let detail = instance.handle(event)
            appendLog(for: item, message: event.rawValue + (detail.isEmpty ? "" : " · " + detail))
            return created
        }
    }

    /// 只预热一次性策略，已禁用的模块必须显式启用后才能再次启动。
    package func prewarm(_ policy: ModuleLaunchPolicy) {
        for item in activationCandidates
        where item.type.launchPolicy == policy && !disabledModuleIDs.contains(item.id) {
            enqueue(.prewarm(item))
        }
    }

    package func notifyTermination() {
        for item in storage.creationOrder.reversed() {
            withModuleCallback(item.id) {
                (instances[item.id] as? ApplicationLifecycle)?.applicationWillTerminate()
            }
        }
    }

    /// 在同一条命令中完成预热，避免连接后立刻断开时遗留启动命令重新创建实例。
    package func prewarmScene(_ policy: ModuleLaunchPolicy, generation: UUID) async {
        guard generation == contextGeneration else {
            return
        }
        for item in activationCandidates
        where item.type.launchPolicy == policy && !disabledModuleIDs.contains(item.id) {
            guard generation == contextGeneration else {
                return
            }
            await beginActivation(item, intent: .prewarm)
        }
    }

    /// 只恢复宿主已经到达的生命周期阶段。重入注销后不得启动下一个阶段。
    package func resumeSession() async {
        guard !isDisconnected else {
            return
        }
        // 三段预热属于一次登录，业务回调可以在任意阶段请求退出。
        let epoch = contextGeneration
        await prewarmScene(.sessionStart, generation: epoch)
        guard epoch == contextGeneration else {
            return
        }
        if lifecycle.scene != nil {
            await prewarmScene(.sceneConnection, generation: epoch)
        }
        guard epoch == contextGeneration else {
            return
        }
        if lifecycle.hasActivated {
            await prewarmScene(.firstActivation, generation: epoch)
        }
    }

    /// Core 先提交场景状态，再由模块包按创建顺序通知实例。离开前台、断开和终止采用逆序。
    package func broadcast(_ transition: ModuleTransition) {
        switch transition {
        case .launched:
            for item in storage.creationOrder {
                withModuleCallback(item.id) {
                    (instances[item.id] as? ApplicationLifecycle)?.applicationDidFinishLaunching()
                }
            }
        case .protectedData(let available):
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
        case .connected(let scene):
            for item in storage.creationOrder {
                withModuleCallback(item.id) {
                    (instances[item.id] as? SceneLifecycle)?.sceneDidConnect(scene)
                }
            }
        case .resignActive:
            for item in storage.creationOrder.reversed() {
                withModuleCallback(item.id) {
                    (instances[item.id] as? SceneLifecycle)?.sceneWillResignActive()
                }
            }
        case .disconnect:
            for item in storage.creationOrder.reversed() {
                withModuleCallback(item.id) {
                    (instances[item.id] as? SceneLifecycle)?.sceneDidDisconnect()
                }
            }
        case .background:
            for item in storage.creationOrder.reversed() {
                withModuleCallback(item.id) {
                    (instances[item.id] as? SceneLifecycle)?.sceneDidEnterBackground()
                }
                dispatchLifecycleEvent(.background, to: item)
            }
        case .foreground:
            for item in storage.creationOrder {
                withModuleCallback(item.id) {
                    (instances[item.id] as? SceneLifecycle)?.sceneWillEnterForeground()
                }
                dispatchLifecycleEvent(.foreground, to: item)
            }
        case .active:
            for item in storage.creationOrder {
                withModuleCallback(item.id) {
                    (instances[item.id] as? SceneLifecycle)?.sceneDidBecomeActive()
                }
            }
        }
    }
}
