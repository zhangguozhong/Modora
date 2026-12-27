import Foundation

/// 一个窗口只绑定一个管理器。标识由宿主提供，UIKit 使用系统会话标识。
public struct SceneContext: Equatable, Sendable {
    public let id: String
    public init(id: String = UUID().uuidString) {
        self.id = id
    }
}

/// 失活可能只是系统弹窗或控制中心，不能把它直接解释为进入后台。
public enum SceneActivationState: Sendable {
    case unattached
    case foregroundInactive
    case foregroundActive
    case background
}

/// 新模块只同步当前状态，不重放历史点击、推送、内存警告等一次性事件。
public struct LifecycleSnapshot: Sendable {
    public let hasLaunched: Bool
    public let scene: SceneContext?
    public let sceneState: SceneActivationState
    public let isProtectedDataAvailable: Bool?
}
