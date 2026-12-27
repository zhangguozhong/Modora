import Foundation

/// 模块实例始终归单个管理器所有。application 仅允许跨登录会话保留，不代表跨窗口共享。
/// 跨窗口共享对象应使用 ServiceScope.application，显式销毁和窗口断开仍会移除实例。
public enum ModuleLifetime {
    case application
    case session
}
