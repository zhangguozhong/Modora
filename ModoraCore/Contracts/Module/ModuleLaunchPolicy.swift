/// 启动策略只预热声明的模块及其依赖。默认按需，预热过程不生成页面和导航历史。
public enum ModuleLaunchPolicy: Sendable {
    case onDemand
    case applicationLaunch
    case sceneConnection
    case firstActivation
    case sessionStart
}
