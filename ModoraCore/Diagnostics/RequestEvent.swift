import Foundation

/// 调度阶段错误独立于 ModoraError，保留旧业务对公开枚举的穷举。
public enum RequestFailure: Error, Equatable, Sendable {
    case queueTimeout, totalTimeout, activationTimeout, capacity, replaced, unavailable
}

/// 各阶段使用单调时钟，单位为秒。工厂调用可能嵌套在构建或准备之内，不能直接相加。
public struct RequestTimings: Sendable {
    public package(set) var preparation: TimeInterval = 0
    public package(set) var validation: TimeInterval = 0
    public package(set) var construction: TimeInterval = 0
    public package(set) var services: TimeInterval = 0
    public package(set) var commit: TimeInterval = 0
    public package(set) var rollback: TimeInterval = 0
}

/// 仅包含值，不保留路由参数、页面、错误上下文或用户输入。
public struct RequestEvent: Sendable {
    public let id: UUID
    public let operationID: UUID?
    /// 只关联公开的访问令牌，不保留路由和用户数据。
    public let sourcePresentationID: UUID?
    public let destinationPresentationID: UUID?
    /// 安全回退仅标记请求性质，不上报具体页面参数。
    public let isNavigationFallback: Bool
    public let succeeded: Bool
    public let timings: RequestTimings
    /// 各段累计值互斥。执行段包含事务与命令开销，事务内部细分仍读取 timings。
    public let reviewDuration: TimeInterval
    public let suspensionDuration: TimeInterval
    public let executionDuration: TimeInterval
    public let queueDuration: TimeInterval
    public let activationDuration: TimeInterval
    public let elapsed: TimeInterval
    public let failure: RequestFailure?
    public let cancelled: Bool
}
