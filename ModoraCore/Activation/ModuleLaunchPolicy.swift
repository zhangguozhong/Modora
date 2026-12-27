/// 启动策略只预热声明的模块及其依赖。默认按需，预热过程不生成页面和导航历史。
public enum ModuleLaunchPolicy: Sendable {
    case onDemand
    case applicationLaunch
    case sceneConnection
    case firstActivation
    case sessionStart
}

/// 只用于必须在宿主启动回调返回前完成的工作，如注册后台任务。
/// 静态方法无需创建模块实例，不能在此等待异步 prepare 或进行阻塞式 IO。
@MainActor
public protocol ApplicationLaunchRegistration {
    static func registerAtLaunch()
}
