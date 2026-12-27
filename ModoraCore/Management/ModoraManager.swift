import Combine
import Foundation
#if !MODORA_COCOAPODS
import ModoraRegistry
#endif

/// 每个导航上下文持有一个容器。状态变化集中到主执行器，生命周期回调触发的新操作也会排队。
@MainActor
public final class ModoraManager: ObservableObject {
    /// 发现时的入口全集。卸载只会禁用入口，重新启用时无需再扫描镜像。
    public let modules: [ModuleDescriptor]
    @Published
    public internal(set) var configurationIssues: [ModoraError]
    @Published
    public internal(set) var disabledModuleIDs: Set<ModuleDescriptor.ID> = []
    let registryIssues: [ModoraError]
    let modulesByID: [ModuleDescriptor.ID: ModuleDescriptor]
    var cleanupActionsByModule: [ModuleDescriptor.ID: ModuleCleanupActions] = [:]

    // 连接意图先于异步队列更新，切换窗口时能立即作废旧请求。
    var requestedSceneContext: SceneContext?
    let idleClock = IdleReclamationTimer()

    public let applicationContext: ApplicationContext
    let lifecycle = LifecycleState()
    public var lifecycleSnapshot: LifecycleSnapshot {
        lifecycle.snapshot
    }
    public var sceneActivationState: SceneActivationState {
        lifecycle.phase
    }
    var canNavigate: Bool {
        !isDisconnected && !isPaused && lifecycle.phase != .background
    }

    let events = EventDispatcher()
    var isDisconnected = false

    @Published
    public internal(set) var moduleStates: [ModuleDescriptor.ID: ModuleState] = [:]
    @Published
    public internal(set) var instances: [ModuleDescriptor.ID: any ApplicationModule] = [:]
    @Published
    public internal(set) var logs: [String] = []
    @Published
    public internal(set) var isPaused = false
    @Published
    public internal(set) var lastError: ModoraError?

    @Published
    var presentation: Presentation?
    public var activeModuleID: ModuleDescriptor.ID? {
        presentation?.id
    }

    /// 纯 Swift 返回数据，UIKit 返回控制器，SwiftUI 返回视图。无页面的业务返回 nil。
    public var currentPage: Any? {
        presentation?.page
    }

    /// 同一模块多次访问也产生新标识，防止 SwiftUI 复用旧页面状态。
    public var presentationID: UUID? {
        presentation?.token
    }

    /// UIKit 通过发布的值同步子控制器，不依赖 SwiftUI 的重绘周期。
    public var pageChanges: AnyPublisher<Any?, Never> {
        $presentation.map {
            $0?.page
        }.eraseToAnyPublisher()
    }

    /// 构建依赖前执行入口检查。返回 false 会拒绝本次导航。
    public var shouldOpenModule: ((ModuleDescriptor) -> Bool)?

    /// 仅对携带路由请求的导航执行检查，例如按会话状态判断是否允许访问。
    public var shouldOpenRoute: ((any ModuleRoute) -> Bool)?
    public var onDiagnostic: ((String) -> Void)?

    /// 各实例最近一次异步准备至创建回调结束的耗时，单位为秒，不含页面绘制。
    public internal(set) var startupDurations: [ModuleDescriptor.ID: TimeInterval] = [:]

    struct Presentation {
        let id: ModuleDescriptor.ID
        let route: (any ModuleRoute)?
        let token: UUID
        let page: Any?
    }

    var history: [(ModuleDescriptor, (any ModuleRoute)?)] = []
    @Published
    public internal(set) var canGoBack = false

    public func goBack() {
        enqueue(.back)
    }

    var moduleCatalog: ModuleCatalog
    var serviceContainer = ServiceContainer()

    // 注入关系由依赖图维护，实际创建顺序只用于生命周期与同组排序。
    var graph = DependencyGraph()
    var liveModulesInCreationOrder: [ModuleDescriptor] = []

    // 临时状态随事务一起释放，不让旧的准备任务或缓存混入下一次命令。
    var activation: ModuleActivationTransaction?
    let scheduler = ModuleCommandScheduler()
    var exitingToken: UUID?
    var contextGeneration = UUID()
    var logSequence = 0

    public let configuration: ModoraConfiguration

    /// 显式启动的服务视为宿主持有的根节点，直至销毁、卸载或会话重置。
    var pinnedModuleIDs = Set<ModuleDescriptor.ID>()

    public let subApps: [ModuleDescriptor]
    public let bizModules: [ModuleDescriptor]

    /// 默认复用进程快照。显式传入类型可以用于测试隔离或接入新加载的动态库。
    /// 按类型身份去重，避免同名类冲突。历史长度、导航上限与日志容量各自独立。
    public init(
        types: [Any.Type]? = nil,
        configuration: ModoraConfiguration = .init(),
        applicationContext: ApplicationContext? = nil
    ) {
        self.applicationContext = applicationContext ?? .shared
        let items = RegisteredModuleTypes.shared.descriptors(
            for: types ?? ModoraTypeRegistry.types()
        )
        modules = items
        subApps = items.filter {
            $0.isSubApp
        }
        bizModules = items.filter {
            !$0.isSubApp
        }
        modulesByID = Dictionary(
            uniqueKeysWithValues: items.map {
                ($0.id, $0)
            }
        )
        registryIssues =
            types == nil ? ModoraTypeRegistry.snapshot.issues.map(ModoraError.discoveryFailed) : []
        moduleCatalog = ModuleCatalog(items)
        configurationIssues = registryIssues + moduleCatalog.issues
        self.configuration = configuration.normalized
        lastError = configurationIssues.first
        moduleStates = Dictionary(
            uniqueKeysWithValues: items.map {
                ($0.id, .registered)
            }
        )
        lifecycle.hasLaunched = self.applicationContext.hasLaunched
        lifecycle.protectedData = self.applicationContext.isProtectedDataAvailable
        self.applicationContext.attach(self)
    }

    /// 业务模块也可仅由依赖注入按需启动。显式启动不切换当前页面，不写入返回历史。
    public func start<M: BizModule>(_ type: M.Type) {
        guard EventExecution.current?.valid != false else {
            return
        }
        guard let item = modulesByID[ObjectIdentifier(type)] else {
            reportError(.moduleNotFound(type))
            return
        }
        enqueue(.start(item))
    }

    /// 按类型查询当前管理器中的描述信息，无需构造模块或匹配类名。
    public func descriptor(for type: any ApplicationModule.Type) -> ModuleDescriptor? {
        modulesByID[ObjectIdentifier(type)]
    }

    /// 打开本容器已登记的入口。调用只提交请求，页面在依赖准备成功后切换。
    public func open(_ item: ModuleDescriptor) {
        guard EventExecution.current?.valid != false else {
            return
        }
        guard let local = modulesByID[item.id] else {
            reportError(.moduleNotFound(item.type))
            return
        }
        enqueue(.open(local))
    }

    /// 按路由请求的实际类型查找唯一目标，不需要模块名或 URL 映射表。
    public func open(_ route: any ModuleRoute) {
        enqueue(.route(route))
    }

    /// 禁用入口并撤销相关服务和路由。默认拒绝卸载仍有使用者的模块。
    /// 卸载影响当前容器中的运行状态，不移除已链接的代码。
    public func unload(_ item: ModuleDescriptor, policy: ModuleUnloadPolicy = .safe) {
        guard EventExecution.current?.valid != false else {
            return
        }
        guard let local = modulesByID[item.id] else {
            reportError(.moduleNotFound(item.type))
            return
        }
        // 准备阶段的实例还未发布。先请求取消，等待当前操作回滚后再变更索引。
        activation?.cancelIfAffected(by: item.id, policy: policy, graph: graph)
        enqueue(.unload(local, policy))
    }

    /// 恢复模块的索引，保留按需初始化行为。级联禁用的其他模块需要分别恢复。
    public func enable(_ item: ModuleDescriptor) {
        guard EventExecution.current?.valid != false else {
            return
        }
        guard let local = modulesByID[item.id] else {
            reportError(.moduleNotFound(item.type))
            return
        }
        enqueue(.enable(local))
    }

    /// 触发一次内存压力回收。当前页面、常驻模块和它们仍需要的依赖会保留。
    public func handleMemoryPressure() {
        enqueue(.sweep(.memoryPressure))
    }

    /// 销毁实例但保留入口。若仍有实例依赖该模块，容器会拒绝操作。
    public func destroyInstance(_ item: ModuleDescriptor) {
        guard EventExecution.current?.valid != false else {
            return
        }
        guard let local = modulesByID[item.id] else {
            reportError(.moduleNotFound(item.type))
            return
        }
        enqueue(.destroy(local))
    }

    /// 业务暂停仅阻止界面跳转，不伪造系统前后台事件，也不阻止后台服务启动。
    public func setPaused(_ value: Bool) {
        enqueue(.pause(value))
    }

    /// 取消未完成的准备工作，释放所有实例并清理应用和会话缓存。
    public func destroyAllInstances() {
        reset(scope: .allInstances)
    }

    /// 结束当前会话，保留应用级实例及其应用级服务。
    public func resetSession() {
        reset(scope: .session)
    }

    /// 新登录会话建立后按声明恢复预热。退出登录只负责清理，不会自动启动下一位用户的业务。
    public func startSession() {
        enqueue(.startSession)
    }

    func reportError(_ error: ModoraError) {
        lastError = error
        onDiagnostic?(error.localizedDescription)
    }

    func appendLog(for item: ModuleDescriptor, message: @autoclosure () -> String) {
        guard configuration.isLoggingEnabled else {
            return
        }
        logSequence += 1
        let line = "\(logSequence)  \(item.name)  \(message())"
        if configuration.maximumLogCount > 0 {
            logs.insert(line, at: 0)
            if logs.count > configuration.maximumLogCount {
                logs.removeLast()
            }
        }
        onDiagnostic?(line)
    }
}
