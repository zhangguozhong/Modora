import Foundation

/// 应用事件由上下文广播，场景事件只进入所属窗口的命令队列。
package enum LifecycleChange {
    case launched
    case timeChanged
    case protectedData(Bool)
    case connect(SceneContext)
    case phase(SceneActivationState)
}

@MainActor
package final class LifecycleState {
    package var binding = SceneBinding.unconnected
    package var scene: SceneContext? {
        binding.scene
    }
    /// 主线程同步记录最新意图，串行队列仍按提交顺序发送生命周期回调。
    var requested = SceneBinding.unconnected
    var requestedPhase = SceneActivationState.unattached
    var phase = SceneActivationState.unattached
    package var hasActivated = false
    var hasLaunched = false
    package var protectedData: Bool?
    package var snapshot: LifecycleSnapshot {
        LifecycleSnapshot(
            hasLaunched: hasLaunched,
            scene: scene,
            connectionState: binding.state,
            sceneState: phase,
            isProtectedDataAvailable: protectedData
        )
    }
}
