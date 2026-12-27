import Combine
import Foundation
#if !MODORA_COCOAPODS
import ModoraRegistry
#endif

/// 单个模块最近一次成功启动的各阶段墙钟耗时，单位为秒。使用单调时钟，
/// 不包括等待上游模块、页面渲染和导航动画。totalDuration 与 startupDurations 一致。
public struct ModuleStartupMetrics: Sendable {
    /// 异步准备及取消检查。
    public let preparationDuration: TimeInterval
    /// 将实例标记为就绪并调用 moduleDidCreate。
    public let creationDuration: TimeInterval
    /// 同步当前窗口快照、分发创建事件及相关框架开销。
    public let lifecycleDuration: TimeInterval
    public let totalDuration: TimeInterval
}

/// 每个导航上下文持有一个容器。状态变化集中到主执行器，生命周期回调触发的新操作也会排队。
@MainActor
public final class ModoraManager: ObservableObject {
    /// 发现时的入口全集。卸载只会禁用入口，重新启用时无需再扫描镜像。
    public let modules: [ModuleDescriptor]
    /// 保留注册顺序，预热时只检查真实模块。启动策略仍在每次事件到达时读取。
    let activationCandidates: [ModuleDescriptor]
    @Published
    public internal(set) var configurationIssues: [ModoraError]
    @Published
    public internal(set) var disabledModuleIDs: Set<ModuleDescriptor.ID> = []
    let registryIssues: [ModoraError]
    let modulesByID: [ModuleDescriptor.ID: ModuleDescriptor]
    var storage = ModuleStorage()

    /// 每次创建都分配新身份。应用级实例跨登录保留，旧任务仍受独立的会话代次约束。
    var instanceOrigins: [ModuleDescriptor.ID: OperationOrigin.Instance] = [:]

    // 连接意图先于异步队列更新，切换窗口时能立即作废旧请求。
    var requestedSceneContext: SceneContext? {
        lifecycle.requested.scene
    }
    /// 与生命周期快照一致，返回队列已经提交的连接状态。
    public var sceneConnectionState: SceneConnectionState {
        lifecycle.binding.state
    }
    var pendingNavigation: OperationCommand?
    var executingNavigation: OperationCommand?
    var deferredBack = false
    let reclamationTimer = IdleReclamationTimer()

    public let applicationContext: ApplicationContext
    let lifecycle = LifecycleState()
    public var lifecycleSnapshot: LifecycleSnapshot {
        lifecycle.snapshot
    }
    public var sceneActivationState: SceneActivationState {
        lifecycle.phase
    }
    var canNavigate: Bool {
        guard !isPaused else {
            return false
        }
        switch lifecycle.binding {
        case .unconnected: return lifecycle.requested.state == .unconnected
        case .disconnected: return false
        case .connected(let scene):
            guard isCurrentScene(scene) else {
                return false
            }
            if configuration.navigationTiming == .automatic {
                return !lifecycle.phase.isBackground && !lifecycle.requestedPhase.isBackground
            }
            return lifecycle.phase.isActive && lifecycle.requestedPhase.isActive
        }
    }

    let events = EventDispatcher()
    var isDisconnected: Bool {
        sceneConnectionState == .disconnected
    }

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
    var presentation: ModulePresentation? {
        didSet {
            // 此处只记录变动，业务回调和事务校验全部结束后才通知宿主。
            deferredBack = false
            needsNavigationUpdate = navigator != nil
        }
    }

    // 同一命令可能多次写入 presentation。只保留是否需要通知，避免为中间状态创建事件队列。
    var needsNavigationUpdate = false
    // 最后一次发给导航器的令牌。进入回调可能使刚写入的页面失效，因此不能用当前令牌代替它。
    var deliveredPresentationID: UUID?

    /// 当前逻辑入口的类型标识。判断子应用是否已进入时应读取此值，无界面入口也可以处于活动状态。
    public var activeModuleID: ModuleDescriptor.ID? {
        presentation?.id
    }

    /// 纯 Swift 返回数据，UIKit 返回控制器，SwiftUI 返回视图。无页面的业务返回 nil。
    public var currentPage: Any? {
        presentation?.page
    }

    /// 当前页面可用的路由器。不要用全局单例跨窗口保存。
    public var currentRouter: ModuleRouter? {
        presentation?.router
    }

    /// 同一模块多次访问也产生新标识，防止 SwiftUI 复用旧页面状态。
    public var presentationID: UUID? {
        presentation?.token
    }

    /// UIKit 通过发布的值同步子控制器，不依赖 SwiftUI 的重绘周期。
    /// 订阅后会立即收到当前值。跨模块时可能依次收到 nil 和新页面，闭包应直接使用收到的值。
    /// 若宿主只需要最终结果或需要区分打开与返回，请使用 ModuleNavigator。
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

    /// 与原来的总耗时字典共用模块标识。回滚恢复上次成功记录，卸载时一并清除。
    public internal(set) var startupMetrics: [ModuleDescriptor.ID: ModuleStartupMetrics] = [:]

    /// 导航器与管理器同生命周期。未注入时沿用默认容器或纯数据模式。
    public private(set) var navigator: (any ModuleNavigator)?

    /// 创建由宿主负责页面展示的管理器。每个 Scene 通常只需创建一次。
    ///
    /// - Parameters:
    ///   - types: 指定可用类型集合。省略时复用自动发现的注册结果。
    ///   - services: 独立服务工厂，与自动发现的服务使用相同的冲突检测和缓存规则。
    ///   - configuration: 本管理器的历史容量、连续导航次数上限和事件超时等配置。
    ///   - applicationContext: 共享进程级服务和事件的上下文。省略时使用默认共享上下文。
    ///   - navigator: 接收本窗口导航结果的对象。若使用内置容器，调用不带此参数的初始化方法即可。
    public convenience init(
        types: [Any.Type]? = nil,
        services: [ServiceFactory] = [],
        configuration: ModoraConfiguration = .init(),
        applicationContext: ApplicationContext? = nil,
        navigator: any ModuleNavigator
    ) {
        self.init(
            types: types,
            services: services,
            configuration: configuration,
            applicationContext: applicationContext
        )
        self.navigator = navigator
    }

    // 返回时按入口和原请求重建页面。路由参数应尽量使用轻量数据，避免间接持有旧页面。
    var history = NavigationHistory()
    /// 表示管理器中还有返回记录。宿主导航栈可能同时包含未由 Modora 管理的页面。
    @Published
    public internal(set) var canGoBack = false

    /// 提交一次逻辑返回请求。无历史或当前禁止导航时忽略请求。
    /// 原生返回手势由宿主桥接，只有确认返回后才应提交，避免取消手势时误消费历史。
    public func goBack() {
        enqueue(.back)
    }

    let independentServices: [ServiceDescriptor]
    var catalog: RegistrationCatalog
    var serviceContainer = ServiceContainer()
    let dependencies = DependencyTracker()
    /// 与展示快照同一次提交或清空。断窗时无需读取 Published 或重新查询目录。
    var standalonePresentation: ModuleDescriptor?
    var pageScope: PageScope? {
        dependencies.page
    }
    var routeScopes: RouteScopeStore {
        dependencies.components
    }
    lazy var releaseCoordinator = RouteReleaseCoordinator(manager: self)

    // 临时状态随事务一起释放，不让旧的准备任务或缓存混入下一次命令。
    /// 每个窗口至多一个模块正在准备。弱引用只用于检查跨窗口异步等待环。
    weak var activePreparation: ServiceResolution?
    var currentOperation: OperationTransaction?
    let scheduler = CommandScheduler()
    var exitingToken: UUID?
    var contextGeneration = UUID()
    var logSequence = 0

    public let configuration: ModoraConfiguration

    public let subApps: [ModuleDescriptor]
    /// 路由组单独列出，避免混入服务列表或子应用菜单。
    public let routeProviders: [ModuleDescriptor]
    public let bizModules: [ModuleDescriptor]

    /// 默认复用进程快照。显式传入类型可以用于测试隔离或接入新加载的动态库。
    /// 按类型身份去重，避免同名类冲突。历史长度、导航上限与日志容量各自独立。
    public init(
        types: [Any.Type]? = nil,
        services: [ServiceFactory] = [],
        configuration: ModoraConfiguration = .init(),
        applicationContext: ApplicationContext? = nil
    ) {
        self.applicationContext = applicationContext ?? .shared
        let source = types ?? ModoraTypeRegistry.types()
        independentServices = ServiceCatalog.independent(source, factories: services)
        let items = RegisteredModuleTypes.shared.descriptors(for: source)
        modules = items
        activationCandidates = items.filter {
            $0.routeProvider == nil
        }
        subApps = items.filter {
            $0.isSubApp
        }
        bizModules = items.filter {
            !$0.isSubApp && $0.routeProvider == nil
        }
        routeProviders = items.filter {
            $0.routeProvider != nil
        }
        modulesByID = Dictionary(
            uniqueKeysWithValues: items.map {
                ($0.id, $0)
            }
        )
        registryIssues =
            types == nil ? ModoraTypeRegistry.snapshot.issues.map(ModoraError.discoveryFailed) : []
        catalog = RegistrationCatalog(items, byID: modulesByID, independent: independentServices)
        configurationIssues = registryIssues + catalog.issues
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
        guard acceptsInput else {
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

    /// 通过路由提供者本身获取管理描述，不要求宿主识别内部适配类型。
    public func descriptor<P: RouteProviding>(for provider: P.Type) -> ModuleDescriptor? {
        modulesByID[ObjectIdentifier(modoraRouteType(provider))]
    }

    /// 打开本容器已登记的入口。调用只提交请求，页面在依赖准备成功后切换。
    public func open(_ item: ModuleDescriptor) {
        guard acceptsInput else {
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
        guard acceptsInput else {
            return
        }
        guard let local = modulesByID[item.id] else {
            reportError(.moduleNotFound(item.type))
            return
        }
        // 上游可能已经完成创建。先请求取消，等待事务逆序补偿后再变更索引。
        currentOperation?.cancelIfAffected(by: item.id, policy: policy, graph: dependencies.graph)
        // 同一调用栈中先释放组件再卸载时，确保清理命令排在卸载之前。
        releaseCoordinator.scheduleIfNeeded()
        enqueue(.unload(local, policy))
    }

    /// 恢复模块的索引，保留按需初始化行为。级联禁用的其他模块需要分别恢复。
    public func enable(_ item: ModuleDescriptor) {
        guard acceptsInput else {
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
        guard acceptsInput else {
            return
        }
        guard let local = modulesByID[item.id] else {
            reportError(.moduleNotFound(item.type))
            return
        }
        releaseCoordinator.scheduleIfNeeded()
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

}
