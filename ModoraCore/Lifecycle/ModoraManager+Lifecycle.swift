import Foundation

extension ModoraManager {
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
        if !state.isActive && state != .unattached { commandReview?.willDeactivate() }
        // 异步准备会让出主执行器。先撤销尚未提交的展示，不能等待排在其后的阶段命令。
        if !permitsNavigation(lifecycle.requested, state),
            let transaction = pendingUI?.owner ?? currentOperation,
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

    func apply(_ change: LifecycleChange, generation: UUID) async {
        switch change {
        case .launched:
            guard !lifecycle.hasLaunched else {
                return
            }
            lifecycle.hasLaunched = true
            moduleOperations?.broadcast(.launched)
        case .protectedData(let available):
            lifecycle.protectedData = available
            moduleOperations?.broadcast(.protectedData(available))
        case .timeChanged:
            moduleOperations?.broadcast(.timeChanged)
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
            // 重新连接不一定改变会话代次，仍要唤醒挂载中的注入视图。
            notifyInjectionChange()
            moduleOperations?.broadcast(.connected(scene))
            await moduleOperations?.prewarmScene(.sceneConnection, generation: generation)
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
                notifyInjectionChange()
                lifecycle.hasActivated = false
            }
            if old == .foregroundActive {
                moduleOperations?.broadcast(.resignActive)
            }
            if next == .unattached {
                moduleOperations?.broadcast(.disconnect)
                // 清理先于模块销毁，确保回调仍能使用当前窗口的服务。直接替换场景也经过此处。
                if !resourceScopes.isEmpty {
                    releaseResolvedScopes()
                }
                if let item = standalonePresentation {
                    presentationOperations?.exitModule(item)
                }
                // 断开只释放当前窗口的运行资源，持久化恢复数据由宿主在丢弃会话时处理。
                if !storage.creationOrder.isEmpty {
                    moduleOperations?.releaseBatch(
                        dependencies.graph.releaseOrder(storage.creationOrder)
                    )
                }
                serviceCache = nil
                history.removeAll()
                if canGoBack {
                    canGoBack = false
                }
            } else if next == .background {
                moduleOperations?.broadcast(.background)
            } else {
                if !old.isForeground {
                    moduleOperations?.broadcast(.foreground)
                }
                if next == .foregroundActive {
                    moduleOperations?.broadcast(.active)
                    if !lifecycle.hasActivated {
                        lifecycle.hasActivated = true
                        await moduleOperations?.prewarmScene(
                            .firstActivation,
                            generation: generation
                        )
                    }
                    // 在当前激活命令末尾恢复，避免旧请求排在后续的新点击之后。
                    if canNavigate, let pending = pendingNavigation {
                        let request = pendingRequest
                        pendingRequest = nil
                        scheduler.resumeNavigation(pending, source: pendingSource, request: request)
                        pendingNavigation = nil
                    }
                    if canNavigate { commandReview?.didActivate() }
                }
            }
        }
    }

    // 连接意图先于异步队列更新，切换窗口时能立即作废旧请求。
    package var requestedSceneContext: SceneContext? {
        lifecycle.requested.scene
    }
    /// 与生命周期快照一致，返回队列已经提交的连接状态。
    public var sceneConnectionState: SceneConnectionState {
        lifecycle.binding.state
    }

    public var lifecycleSnapshot: LifecycleSnapshot {
        lifecycle.snapshot
    }
    public var sceneActivationState: SceneActivationState {
        lifecycle.phase
    }
    /// 同时检查已消费和待消费的场景状态，避免失活通知尚在队列时提前恢复。
    /// 无窗口项目维持普通 Swift 的直接调用语义。
    package var navigationIsActive: Bool {
        canNavigate
            && (lifecycle.binding.state == .unconnected
                || (lifecycle.phase.isActive && lifecycle.requestedPhase.isActive))
    }

    package var canNavigate: Bool {
        guard !isPaused else {
            return false
        }
        switch lifecycle.binding {
        case .unconnected: return lifecycle.requested.state == .unconnected
        case .disconnected: return false
        case .connected(let scene):
            guard isCurrentScene(scene) else {
                return false
            }
            if configuration.navigation.timing == .automatic {
                return !lifecycle.phase.isBackground && !lifecycle.requestedPhase.isBackground
            }
            return lifecycle.phase.isActive && lifecycle.requestedPhase.isActive
        }
    }
    /// 窗口意图先于串行命令生效。同一轮重连后允许新请求入队，无窗口项目仍可直接调用。
    package var disconnectRequested: Bool { lifecycle.requested.state == .disconnected }
    package var isDisconnected: Bool {
        sceneConnectionState == .disconnected
    }
}
