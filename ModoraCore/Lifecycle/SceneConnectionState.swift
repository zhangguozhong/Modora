/// 连接描述窗口资源的归属。仅凭激活状态无法区分普通 Swift、刚连接和已经断开。
public enum SceneConnectionState: Equatable, Sendable {
    /// 从未绑定窗口。普通 Swift 宿主可以直接调用路由。
    case unconnected
    /// 已建立连接，首个激活回调可能尚未到达。
    case connected
    /// 先前的窗口已断开，重新连接前禁止创建页面。
    case disconnected
    public var isConnected: Bool {
        self == .connected
    }
}

/// 内部只保存一个带上下文的枚举，避免连接标志与窗口对象分开修改。
package enum SceneBinding {
    case unconnected
    case connected(SceneContext)
    case disconnected
    package var scene: SceneContext? {
        if case .connected(let context) = self {
            return context
        }
        return nil
    }
    var state: SceneConnectionState {
        switch self {
        case .unconnected: return .unconnected
        case .connected: return .connected
        case .disconnected: return .disconnected
        }
    }
}
