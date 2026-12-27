/// 由各功能声明中的强引用装配。闭包把当前管理器转发为有确定协议遵循的实现，
/// 入口随注册类型一起链接，既不遍历运行时协议表，也不反向持有管理器。
@MainActor
package final class CapabilityStore {
    package var moduleWindow: (any ModuleWindow)?
    package var module: ((ModoraManager) -> any ModuleOperations)?
    package var routing: ((ModoraManager) -> any RoutingOperations)?
    package var presentation: ((ModoraManager) -> any PresentationOperations)?
    package var makeIndex: (() -> any RouteIndex)?
}

/// Core 仅通知注册身份失效。指标、计时器和具体保留策略由 Module 维护。
@MainActor
package protocol ModuleWindow: AnyObject {
    func discardMetrics(_ id: ObjectIdentifier)
}
