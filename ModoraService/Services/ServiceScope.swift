import ModoraCore
/// application 在显式共享的应用上下文内复用，scene 在当前窗口内复用。
/// session 在登录会话重置时失效。module 按使用者隔离，transient 每次解析重新创建。
public enum ServiceScope {
    case application
    case scene
    case session
    case module
    /// 同一次页面访问内复用，换页、卸载或回滚时释放。模块级注入不能持有页面服务。
    case page
    case transient
}

extension ServiceScope: DependencyBoundary {
    package var allowsModule: Bool {
        self != .application && self != .scene && self != .session
    }
    package var moduleOwned: Bool {
        self == .module
    }
}
