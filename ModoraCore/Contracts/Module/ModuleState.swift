import Foundation

/// 描述当前容器内的模块状态。已销毁的实例可重新创建，已禁用的模块必须先启用。
public enum ModuleState {
    case registered
    case disabled
    case initializing
    case ready
    case active
    case inactive
    case destroying

    /// 已从管理器移除。若事件仍在退出，实际清理可能延后。
    case destroyed
    case failed
}
