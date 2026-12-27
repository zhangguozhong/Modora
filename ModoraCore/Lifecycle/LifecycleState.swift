import Foundation

/// 应用事件由上下文广播，场景事件只进入所属窗口的命令队列。
enum LifecycleChange {
    case launched
    case timeChanged
    case protectedData(Bool)
    case connect(SceneContext)
    case phase(SceneActivationState)
}

@MainActor
final class LifecycleState {
    var scene: SceneContext?
    var phase = SceneActivationState.unattached
    var hasActivated = false
    var isForeground = false
    var hasLaunched = false
    var protectedData: Bool?
    var snapshot: LifecycleSnapshot {
        LifecycleSnapshot(
            hasLaunched: hasLaunched,
            scene: scene,
            sceneState: phase,
            isProtectedDataAvailable: protectedData
        )
    }
}
