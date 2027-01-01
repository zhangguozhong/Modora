import Foundation

/// 容器派发的生命周期事件。离开页面后实例仍可能保留，销毁时才释放模块资源。
public enum ModuleLifecycleEvent: String {
    case create = "创建"
    case enter = "进入"
    case exit = "退出"
    case background = "进入后台"
    case foreground = "返回前台"
    case destroy = "销毁"
}
