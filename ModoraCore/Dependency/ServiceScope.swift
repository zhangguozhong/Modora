/// application 在显式共享的应用上下文内复用，scene 在当前窗口内复用。
/// session 在登录会话重置时失效。module 按使用者隔离，transient 每次解析重新创建。
public enum ServiceScope {
    case application
    case scene
    case session
    case module
    case transient
}
