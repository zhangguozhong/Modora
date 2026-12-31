import ModoraCore

/// 在页面展示期间向发起方发送零次或多次通知。仅在传入 callbacks 时建立订阅。
/// Callbacks 可以是 () -> Void、(Value) -> Void，或保存这些可选闭包的结构体。
/// 枚举也可以直接作为 Value。多个相关字段建议组合为一个业务值。
/// 跨模块使用时，请公开回调结构体的初始化方法及需要发送的成员。
/// 请勿把闭包另存入路由参数，返回历史会保留路由，且不会恢复订阅。
public protocol CallbackRoute: ModuleRoute {
    associatedtype Callbacks
}
