/// 管理器按值保存配置。每个窗口或用户会话可以有不同的导航和日志策略。
public struct ModoraConfiguration: Equatable, Sendable {
    /// 任务保护按每个窗口独立计数。上限只约束已中断但尚未退出的任务，不限制正常打开次数。
    public struct TaskLimits: Equatable, Sendable {
        public var perModule = 1
        public var perWindow = 32
        public init() {}
    }
    /// 时间单位均为秒。默认保留既有无限等待策略，系统事件仍使用原有预算。
    public struct Timeout: Equatable, Sendable {
        /// 从入队开始计算。等待前台激活使用独立预算，total 始终从首次提交计算。
        public var queueWait: Double?
        public var total: Double?
        public var navigationDeferral: Double?
        public var modulePreparation: Double?
        /// 入口校验默认不限时。非正或非有限值立即拒绝，已取消任务退出后才释放借用的资源。
        public var entryValidation: Double?
        public var operation: Double?
        public var systemEvent: Double

        public init(
            queueWait: Double? = nil,
            total: Double? = nil,
            navigationDeferral: Double? = nil,
            modulePreparation: Double? = nil,
            entryValidation: Double? = nil,
            operation: Double? = nil,
            systemEvent: Double = 25
        ) {
            self.queueWait = queueWait
            self.total = total
            self.navigationDeferral = navigationDeferral
            self.modulePreparation = modulePreparation
            self.entryValidation = entryValidation
            self.operation = operation
            self.systemEvent = systemEvent
        }
    }
    /// 默认按路由重新构造目标。保留深度限制当前导航栈内的存活访问，不持久化任何闭包。
    public enum PageRetention: Equatable, Sendable {
        case rebuild
        case retained(maximumDepth: Int)
    }
    public struct Navigation: Equatable, Sendable {
        /// 设为零可禁用返回栈，不影响重定向跳数限制。
        public var maximumHistoryCount: Int
        public var maximumNavigationHops: Int
        public var timing: NavigationTimingPolicy
        public var retention: PageRetention

        /// 允许内置栈适配器在跨子应用打开路由时保留来源实例、页面和服务。
        /// 默认关闭，旧工程继续在切换子应用时交出独占资源。开启后，最后一次访问
        /// 结束才派发退出。页面可见性仍由宿主决定，显式打开子应用首页仍是正式切换。
        public var retainsSubApplications = false

        public init(
            maximumHistoryCount: Int = 128,
            maximumNavigationHops: Int = 128,
            timing: NavigationTimingPolicy = .automatic,
            retention: PageRetention = .rebuild
        ) {
            self.maximumHistoryCount = maximumHistoryCount
            self.maximumNavigationHops = maximumNavigationHops
            self.timing = timing
            self.retention = retention
        }
    }
    public struct Diagnostics: Equatable, Sendable {
        /// 仅控制普通日志。关闭后 lastError 和错误诊断回调仍然工作。
        public var isEnabled: Bool
        public var maximumLogCount: Int

        public init(isEnabled: Bool = true, maximumLogCount: Int = 100) {
            self.isEnabled = isEnabled
            self.maximumLogCount = maximumLogCount
        }
    }

    /// 分组直接存储。只在管理器接收配置时统一规范化，逐项写入不会重置同组其他字段。
    public var navigation: Navigation
    public var diagnostics: Diagnostics
    public var timeout: Timeout
    public var taskLimits: TaskLimits
    /// 只限制普通等待请求，生命周期、回收、重置和系统事件始终能够入队。
    public var maximumPendingRequests: Int?
    /// 已完成通知身份的最大保留数量。零只合并正在处理的重复回调。
    public var notificationHistoryLimit: Int

    public init(
        navigation: Navigation = .init(),
        diagnostics: Diagnostics = .init(),
        timeout: Timeout = .init(),
        taskLimits: TaskLimits = .init(),
        maximumPendingRequests: Int? = nil,
        notificationHistoryLimit: Int = 128
    ) {
        self.navigation = navigation
        self.diagnostics = diagnostics
        self.timeout = timeout
        self.taskLimits = taskLimits
        self.maximumPendingRequests = maximumPendingRequests
        self.notificationHistoryLimit = notificationHistoryLimit
    }

    /// 统一处理构造后被修改的非法值。始终允许执行首个导航命令。
    var normalized: Self {
        var value = self
        value.navigation.maximumNavigationHops = max(1, navigation.maximumNavigationHops)
        value.navigation.maximumHistoryCount = max(0, navigation.maximumHistoryCount)
        value.diagnostics.maximumLogCount = max(0, diagnostics.maximumLogCount)
        value.notificationHistoryLimit = max(0, notificationHistoryLimit)
        value.taskLimits.perWindow = max(1, taskLimits.perWindow)
        value.taskLimits.perModule = max(1, taskLimits.perModule)
        return value
    }
}
