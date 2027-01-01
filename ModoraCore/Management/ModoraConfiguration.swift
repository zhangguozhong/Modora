/// 管理器按值保存配置。每个窗口或用户会话可以有不同的导航和日志策略。
public struct ModoraConfiguration: Equatable, Sendable {
    /// 任务保护按每个窗口独立计数。上限只约束已中断但尚未退出的任务，不限制正常打开次数。
    public struct TaskLimits: Equatable, Sendable {
        public var perModule = 1
        public var perWindow = 32
        public init() {}
    }
    public var taskLimits = TaskLimits()

    /// 时间单位均为秒。默认保留既有无限等待策略，系统事件仍使用原有预算。
    public struct Timeout: Equatable, Sendable {
        /// 从入队开始计算。等待前台激活使用独立预算，total 始终从首次提交计算。
        public var queueWait: Double?
        public var total: Double?
        public var navigationDeferral: Double?
        public var modulePreparation: Double?
        public var entryValidation: Double?
        public var operation: Double?
        public var systemEvent: Double
    }
    /// 默认按路由重新构造目标。保留模式仅在同一业务入口内保存访问对象，不持久化任何闭包。
    public enum PageRetention: Equatable, Sendable {
        case rebuild
        case retained(maximumDepth: Int)
    }
    private var pageRetention: PageRetention = .rebuild
    public struct Navigation: Equatable, Sendable {
        public var maximumHistoryCount: Int
        public var maximumNavigationHops: Int
        public var timing: NavigationTimingPolicy
        public var retention: PageRetention = .rebuild
    }
    public struct Diagnostics: Equatable, Sendable {
        public var isEnabled: Bool
        public var maximumLogCount: Int
    }
    /// 原有平铺属性仍为唯一存储。分组修改通过值类型写回，不会产生两份互相覆盖的配置。
    public var navigation: Navigation {
        get {
            Navigation(
                maximumHistoryCount: maximumHistoryCount,
                maximumNavigationHops: maximumNavigationHops,
                timing: navigationTiming,
                retention: pageRetention
            )
        }
        set {
            maximumHistoryCount = newValue.maximumHistoryCount
            maximumNavigationHops = newValue.maximumNavigationHops
            navigationTiming = newValue.timing
            pageRetention = newValue.retention
        }
    }
    public var diagnostics: Diagnostics {
        get {
            Diagnostics(isEnabled: isLoggingEnabled, maximumLogCount: maximumLogCount)
        }
        set {
            isLoggingEnabled = newValue.isEnabled
            maximumLogCount = newValue.maximumLogCount
        }
    }
    private var preparationBudget: Double?
    /// 只限制普通等待请求，生命周期、回收、重置与系统事件始终能够入队。
    public var maximumPendingRequests: Int?
    private var queueBudget: Double?
    private var totalBudget: Double?
    private var deferralBudget: Double?
    private var operationBudget: Double?
    public var timeout: Timeout {
        get {
            Timeout(
                queueWait: queueBudget,
                total: totalBudget,
                navigationDeferral: deferralBudget,
                modulePreparation: preparationBudget,
                entryValidation: entryValidationTimeout,
                operation: operationBudget,
                systemEvent: eventTimeout
            )
        }
        set {
            queueBudget = newValue.queueWait
            totalBudget = newValue.total
            deferralBudget = newValue.navigationDeferral
            preparationBudget = newValue.modulePreparation
            entryValidationTimeout = newValue.entryValidation
            operationBudget = newValue.operation
            eventTimeout = newValue.systemEvent
        }
    }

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
    /// 非正值或非有限值立即拒绝。超时撤销校验权限并放行队列。
    /// 取消不能强制中止业务代码，任务退出后才释放它借用的资源。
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
        var value = self
        value.maximumNavigationHops = max(1, maximumNavigationHops)
        value.maximumHistoryCount = max(0, maximumHistoryCount)
        value.maximumLogCount = max(0, maximumLogCount)
        value.notificationHistoryLimit = max(0, notificationHistoryLimit)
        value.taskLimits.perWindow = max(1, taskLimits.perWindow)
        value.taskLimits.perModule = max(1, taskLimits.perModule)
        return value
    }
}
