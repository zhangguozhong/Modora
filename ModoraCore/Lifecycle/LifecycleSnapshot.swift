/// 新模块只同步当前状态，不重放历史点击、推送、内存警告等一次性事件。
public struct LifecycleSnapshot: Sendable {
    public let hasLaunched: Bool
    public let scene: SceneContext?
    /// 与 scene 和 sceneState 在同一次状态提交中读取。
    public let connectionState: SceneConnectionState
    public let sceneState: SceneActivationState
    public let isProtectedDataAvailable: Bool?
}
