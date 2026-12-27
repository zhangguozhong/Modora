/// 管理器按值保存配置。每个窗口或用户会话可以有不同的导航和日志策略。
public struct ModoraConfiguration: Equatable, Sendable {
    /// 一次连续处理允许执行的导航命令总数，防止页面互相重定向。
    public var maximumNavigationHops: Int
    /// 仅限制页面展示，不影响后台服务、独立解析和操作路由。
    public var navigationTiming: NavigationTimingPolicy

    /// 设为零可禁用返回栈，不影响导航循环保护。
    public var maximumHistoryCount: Int

    /// 设为零只转发日志、不在内存中保存。负值在管理器初始化时归零。
    public var maximumLogCount: Int

    /// 关闭后不记录普通日志，错误仍通过 lastError 和 onDiagnostic 上报。
    public var isLoggingEnabled: Bool

    /// 系统事件的默认预算（秒），可在提交时根据系统任务剩余时间覆盖。
    public var eventTimeout: Double

    /// 单次子应用进入校验预算（秒）。默认不设期限，避免改变既有项目的等待策略。
    /// 非正值或非有限值立即拒绝。超时会取消校验任务，业务异步操作应响应取消。
    public var entryValidationTimeout: Double?

    /// 已完成通知身份的最大保留数量。零只合并正在处理的重复回调。
    public var notificationHistoryLimit: Int

    public init(
        maximumNavigationHops: Int = 128,
        maximumHistoryCount: Int = 128,
        maximumLogCount: Int = 100,
        isLoggingEnabled: Bool = true,
        eventTimeout: Double = 25,
        notificationHistoryLimit: Int = 128,
        navigationTiming: NavigationTimingPolicy = .automatic,
        entryValidationTimeout: Double? = nil
    ) {
        self.navigationTiming = navigationTiming
        self.maximumNavigationHops = maximumNavigationHops
        self.maximumHistoryCount = maximumHistoryCount
        self.maximumLogCount = maximumLogCount
        self.isLoggingEnabled = isLoggingEnabled
        self.eventTimeout = eventTimeout
        self.entryValidationTimeout = entryValidationTimeout
        self.notificationHistoryLimit = notificationHistoryLimit
    }

    /// 统一处理构造后被修改的非法值。始终允许执行首个导航命令。
    var normalized: Self {
        Self(
            maximumNavigationHops: max(1, maximumNavigationHops),
            maximumHistoryCount: max(0, maximumHistoryCount),
            maximumLogCount: max(0, maximumLogCount),
            isLoggingEnabled: isLoggingEnabled,
            eventTimeout: eventTimeout,
            notificationHistoryLimit: max(0, notificationHistoryLimit),
            navigationTiming: navigationTiming,
            entryValidationTimeout: entryValidationTimeout
        )
    }
}
