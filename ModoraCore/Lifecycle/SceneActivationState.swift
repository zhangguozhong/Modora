/// 失活可能只是系统弹窗或控制中心，不能把它直接解释为进入后台。
public enum SceneActivationState: Equatable, Sendable {
    case unattached
    case foregroundInactive
    case foregroundActive
    case background

    /// 失活仍属于前台，短暂中断恢复时不重复发送进入前台事件。
    public var isForeground: Bool {
        self == .foregroundActive || self == .foregroundInactive
    }
    public var isActive: Bool {
        self == .foregroundActive
    }
    public var isBackground: Bool {
        self == .background
    }
}
