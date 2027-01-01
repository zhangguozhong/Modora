import Combine
import Foundation
import ModoraRegistry

/// 每个导航上下文持有一个容器。状态变化集中到主执行器，生命周期回调触发的新操作也会排队。
@MainActor
public final class ModoraManager: ObservableObject {
    /// 发现时的入口全集。卸载只会禁用入口，重新启用时无需再扫描镜像。
    public let modules: [ModuleDescriptor]
    /// 保留注册顺序，预热时只检查真实模块。启动策略仍在每次事件到达时读取。
    package let activationCandidates: [ModuleDescriptor]
    @Published
    public internal(set) var configurationIssues: [ModoraError]
    @Published
    public internal(set) var disabledModuleIDs: Set<ModuleDescriptor.ID> = []
    let registryIssues: [ModoraError]
    package let modulesByID: [ModuleDescriptor.ID: ModuleDescriptor]
    package var storage = ModuleStorage()

    /// 每次创建都分配新身份。应用级实例跨登录保留，旧任务仍受独立的会话代次约束。
    package var instanceOrigins: [ModuleDescriptor.ID: OperationOrigin.Instance] = [:]

    // 连接意图先于异步队列更新，切换窗口时能立即作废旧请求。
    package var requestedSceneContext: SceneContext? {
        lifecycle.requested.scene
    }
    /// 与生命周期快照一致，返回队列已经提交的连接状态。
    public var sceneConnectionState: SceneConnectionState {
        lifecycle.binding.state
    }
    package var pageCompletion: PageCompletion?
    var pendingRequest: ScheduledRequest?
    // 已提交、尚未交付给导航器的请求不能再次执行构建。窗口恢复时只补交导航凭据。
    var awaitingDelivery: ScheduledRequest?

    deinit {
        // 无 SceneDelegate 的宿主也可能直接释放容器。队列外的前台等待和交付等待
        // 不能再收到激活事件，须主动结算，避免外部保留的请求永远没有终态。
        // 普通 Swift 宿主可直接释放管理器，不一定经过 sceneDidDisconnect。
        // Task 句柄本身可跨执行器取消，业务清理仍在任务原来的执行器中执行。
        for task in pageTasks.values { task.cancel() }
        let pending = pendingRequest
        let delivery = awaitingDelivery
        if pending != nil || delivery != nil {
            Task { @MainActor in
                pending?.reject(CancellationError())
                delivery?.reject(CancellationError())
            }
        }
    }

    // 观察集合只由可选的 Testing 产品持有。最后一个记录器离开后恢复无观察路径。
    package weak var testSink: (any TestSink)?
    public var onRequestEvent: (@MainActor (RequestEvent) -> Void)?
    var pendingSource: OperationOrigin?
    var pendingNavigation: OperationCommand? {
        didSet {
            if pendingNavigation == nil {
                pendingSource = nil
                let previous = pendingRequest
                pendingRequest = nil
                previous?.reject(CancellationError())
            }
        }
    }
    /// 当前消费的命令来源，独立于业务 TaskLocal，避免把调用者的窗口身份当成本窗口。
    var commandSource: OperationOrigin?
    /// 只存目标事务的弱取消闭包，目标提交或回滚时主动摘除。
    var outgoingRequests: [UUID: @MainActor () -> Void] = [:]
    public var onDiagnosticEvent: (@MainActor (DiagnosticEvent) -> Void)?
    var deliveringDiagnostic = false
    var executingNavigation: OperationCommand?
    package var deferredBack = false
    public let applicationContext: ApplicationContext
    package let lifecycle = LifecycleState()
    public var lifecycleSnapshot: LifecycleSnapshot {
        lifecycle.snapshot
    }
    public var sceneActivationState: SceneActivationState {
        lifecycle.phase
    }
    /// 同时检查已消费和待消费的场景状态，避免失活通知尚在队列时提前恢复。
    /// 无窗口项目维持普通 Swift 的直接调用语义。
    package var navigationIsActive: Bool {
        canNavigate
            && (lifecycle.binding.state == .unconnected
                || (lifecycle.phase.isActive && lifecycle.requestedPhase.isActive))
    }

    package var canNavigate: Bool {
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

    package var eventState: (any EventState)?
    /// 窗口意图先于串行命令生效。同一轮重连后允许新请求入队，无窗口项目仍可直接调用。
    package var disconnectRequested: Bool { lifecycle.requested.state == .disconnected }
    package var isDisconnected: Bool {
        sceneConnectionState == .disconnected
    }

    @Published
    public package(set) var moduleStates: [ModuleDescriptor.ID: ModuleState] = [:]
    @Published
    public package(set) var instances: [ModuleDescriptor.ID: any ApplicationModule] = [:]
    @Published
    public internal(set) var logs: [String] = []
    @Published
    public internal(set) var isPaused = false
    @Published
    public package(set) var lastError: ModoraError?

    @Published
    package var presentation: ModulePresentation? {
        didSet {
            // 此处只记录变动，业务回调和事务校验全部结束后才通知宿主。
            if oldValue?.token != presentation?.token {
                activation = retainDepth == 0 ? (presentation?.token ?? UUID()) : UUID()
                cancelPageTasks()
                pendingNative = nil
                commandReview?.invalidate([])
                awaitingDelivery?.reject(RequestFailure.replaced)
                let previous = pageCompletion
                pageCompletion = nil
                previous?.cancel()
                if let presentation {
                    scheduler.running?.didPublish(presentation.token, in: self)
                }
            }
            deferredBack = false
            needsNavigationUpdate = navigator != nil
        }
    }

    // 同一命令可能多次写入 presentation。只保留是否需要通知，避免为中间状态创建事件队列。
    package var needsNavigationUpdate = false
    // 最后一次发给导航器的令牌。进入回调可能使刚写入的页面失效，因此不能用当前令牌代替它。
    package var deliveredPresentationID: UUID?

    /// 当前逻辑入口的类型标识。判断子应用是否已进入时应读取此值，无界面入口也可以处于活动状态。
    public var activeModuleID: ModuleDescriptor.ID? {
        presentation?.id
    }

    /// 构建依赖前执行入口检查。返回 false 会拒绝本次导航。
    public var shouldOpenModule: ((ModuleDescriptor) -> Bool)?

    /// 仅对携带路由请求的导航执行检查，例如按会话状态判断是否允许访问。
    public var shouldOpenRoute: ((any ModuleRoute) -> Bool)?
    public var onDiagnostic: ((String) -> Void)?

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
    package var commandReview: (any CommandReview)?
    package var sharedNavigation: AnyObject?
    package var history = NavigationHistory()
    /// 表示管理器中还有返回记录。宿主导航栈可能同时包含未由 Modora 管理的页面。
    @Published
    public package(set) var canGoBack = false

    let independentServices: [ServiceDescriptor]
    package let capabilities = CapabilityStore()
    package var catalog: RegistrationCatalog
    package var serviceCache: (any ServiceCache)?
    package let dependencies = DependencyTracker()

    /// 仅由当前窗口的适配器观察。转场期间的变更要等到确认或取消后再同步。
    package var exitGuard: ((BackContext) -> Bool)? {
        didSet {
            objectWillChange.send()
            (navigator as? any NavigationPolicyObserving)?.navigationPolicyDidChange()
        }
    }
    /// 无路由的模块首页以及应用统一策略。只在新访问提交前读取，不能放宽路由声明。
    public var navigationPolicyForModule: ((ModuleDescriptor) -> NavigationPolicy?)?
    /// 失败原因只存值，不持有错误对象、页面和登录状态。
    package var failedReceipt: NavigationFallbackContext?
    /// 物理离栈是不可逆边界，所有更早的展示请求失效，其他窗口和独立服务不受影响。
    package var lastConfirmedPop: UUID?
    package var fallbackProvider: ((NavigationFallbackContext) -> (any ModuleRoute)?)?
    package var navigationSequence: UInt64 = 0
    package weak var fallbackRequest: ScheduledRequest?
    package var retiredTicket: UUID?
    package var pendingNative: UUID?
    package var cancelledPageTaskCount = 0
    package var rejectedPageInputCount = 0
    /// 只保存显式通过 router.task 发起的任务。切换访问时先摘除再取消，允许取消回调重入。
    var pageTasks: [UUID: Task<Void, Never>] = [:]
    package var receiver: UUID?
    package var activation = UUID()
    /// 永久关闭后禁止无展示端的请求。正常退回宿主保留连接，仍允许下次打开。
    package var navigationHostClosed = false
    /// 保留策略按窗口固定；上限同时受轻量历史容量约束。
    package private(set) var retainDepth: Int
    // 同一窗口只在调度器空闲时切换展示栈。模块、服务和命令队列仍由窗口管理器持有。
    private struct Parked {
        var top: PresentationEntry?
        let standalone: ModuleDescriptor?
        var history: NavigationHistory
        let host: AnyObject
        let nav: any ModuleNavigator
        let cleanup: @MainActor () -> Void
        var pages: [PresentationEntry] {
            history.entries.compactMap(\.live) + (top.map { [$0] } ?? [])
        }
        @MainActor
        func release() {
            cleanup()
            for page in pages.reversed() {
                page.reply?.cancel()
                page.scope?.release()
            }
        }
    }
    private var parked = [ObjectIdentifier: Parked]()
    private var moving = false
    /// 只接纳普通历史的保序删除。存在接收关系或保护策略时不得猜测新的回调目标。
    package func trimHidden(_ holder: AnyObject, keeping ids: [ObjectIdentifier]) -> Bool {
        let key = ObjectIdentifier(holder)
        guard var state = parked[key], let top = state.top, exitGuard == nil,
            top.view.generation == contextGeneration,
            state.pages.count == state.history.entries.count + 1,
            top.view.navigationPolicy == .standard,
            state.pages.allSatisfy({ $0.view.navigationPolicy == .standard && $0.receiver == nil })
        else { return false }
        let keep = Set(ids)
        let physical = state.pages.compactMap {
            $0.view.page.map { ObjectIdentifier($0 as AnyObject) }
        }
        guard !ids.isEmpty, physical.count == state.pages.count, keep.count == ids.count,
            physical.filter(keep.contains) == ids
        else { return false }
        // 隐藏栈发生原生返回，保留最后仍在物理栈中的原始访问。
        // 此处只迁移同一入口的普通页面，不合成页面、不触发激活。
        if ids.last != physical.last {
            guard physical.starts(with: ids), let next = state.history.entries[ids.count - 1].live,
                next.view.id == top.view.id
            else { return false }
            let victims = state.pages.dropFirst(ids.count)
            state.history.entries.removeSubrange((ids.count - 1)...)
            state.top = next
            parked[key] = state
            for page in victims.reversed() {
                page.reply?.cancel()
                page.scope?.release()
            }
            return true
        }
        var removed = [PresentationEntry]()
        state.history.entries.removeAll { row in
            guard let entry = row.live, let page = entry.view.page,
                !keep.contains(ObjectIdentifier(page as AnyObject))
            else { return false }
            removed.append(entry)
            return true
        }
        parked[key] = state
        for page in removed.reversed() {
            page.reply?.cancel()
            page.scope?.release()
        }
        return true
    }
    package func releaseHidden() { purgeInactive() }
    package var permitsDelayedWrite: Bool {
        guard navigationIsActive, let op = currentOperation, !op.isCancelled else { return false }
        do {
            try op.checkBudget()
            try op.validate(in: self)
            return true
        } catch { return false }
    }
    package var laneDepth: Int { retainDepth }
    package var inactivePages: [PresentationEntry] { parked.values.flatMap(\.pages) }
    func purgeInactive(_ victims: Set<ObjectIdentifier>? = nil) {
        let old = parked.filter { pair in
            guard let victims else { return true }
            return pair.value.pages.contains {
                $0.uses(victims)
                    || ($0.view.route.flatMap {
                        catalog.routes.source(for: ObjectIdentifier(Swift.type(of: $0)))
                    }.map { victims.contains($0) } ?? false)
            }
        }
        for key in old.keys { parked[key] = nil }
        for value in old.values { value.release() }
    }
    package func retireHiddenSession(_ session: any ModuleNavigator) {
        guard let value = parked.first(where: { $0.value.nav === session })?.value else { return }
        evict(value.host)
    }
    package func evict(_ host: AnyObject) {
        guard let old = parked.removeValue(forKey: ObjectIdentifier(host)) else { return }
        let protected = old.pages.contains { $0.view.navigationPolicy != .standard }
        old.release()
        if protected { reportExternalExit() }
    }
    package var occupancy: Int {
        inactivePages.count + retainedEntries.count + (presentation == nil ? 0 : 1)
    }
    /// 切换时整组移交访问、历史、结果接收者和依赖作用域。隐藏页保留实例，但不能继续使用前台权限。
    package func select(
        _ target: AnyObject,
        nav: any ModuleNavigator,
        cleanup: @escaping @MainActor () -> Void
    ) -> Bool {
        guard !moving, scheduler.permitsCacheRead, currentOperation == nil,
            scheduler.running == nil, pendingNative == nil, pendingUI == nil,
            pendingNavigation == nil, awaitingDelivery == nil, fallbackRequest == nil,
            !disconnectRequested,
            let host = hostAttachment, let previous = navigator
        else { return false }
        if host === target { return true }
        moving = true
        defer { moving = false }
        let next = parked.removeValue(forKey: ObjectIdentifier(target))
        let top = presentation.map {
            PresentationEntry(
                view: $0,
                scope: dependencies.detach(),
                reply: pageCompletion,
                receiver: receiver
            )
        }
        parked[ObjectIdentifier(host)] = Parked(
            top: top,
            standalone: standalonePresentation,
            history: history,
            host: host,
            nav: previous,
            cleanup: cleanup
        )
        pageCompletion = nil
        hostAttachment = target
        navigator = next?.nav ?? nav
        history = next?.history ?? NavigationHistory()
        standalonePresentation = next?.standalone
        dependencies.replacePageScope(next?.top?.scope)
        receiver = next?.top?.receiver
        presentation = next?.top?.view
        pageCompletion = next?.top?.reply
        canGoBack = !history.isEmpty
        deliveredPresentationID = presentation?.token
        navigationHostClosed = false
        failedReceipt = nil
        lastConfirmedPop = nil
        return true
    }
    package private(set) var hostAttachment: AnyObject?
    package func install(_ nav: any ModuleNavigator, holder: AnyObject) -> Bool {
        guard hostAttachment == nil, (navigator == nil || navigator === nav), presentation == nil,
            currentOperation == nil, history.isEmpty,
            configuration.maximumHistoryCount > 0
        else { return false }
        if retainDepth == 0 { retainDepth = configuration.maximumHistoryCount }
        navigator = nav
        hostAttachment = holder
        return true
    }
    package func forget(_ holder: AnyObject) {
        guard hostAttachment === holder, presentation == nil, currentOperation == nil else {
            return
        }
        navigator = nil
        hostAttachment = nil
        if case .rebuild = configuration.navigation.retention { retainDepth = 0 }
    }
    package var retainedEntries: [PresentationEntry] {
        retainDepth == 0 ? [] : history.entries.compactMap(\.live)
    }
    /// 与展示快照同一次提交或清空。断窗时无需读取 Published 或重新查询目录。
    package var standalonePresentation: ModuleDescriptor?
    package var pageScope: ResourceScope? {
        dependencies.page
    }
    package var resourceScopes: ScopeStore {
        dependencies.components
    }
    package lazy var releaseCoordinator = ScopeReleaseCoordinator(manager: self)

    // 临时状态随事务一起释放，不让旧的准备任务或缓存混入下一次命令。
    /// 每个窗口至多一个模块正在准备。弱引用只用于检查跨窗口异步等待环。
    weak var activePreparation: ServiceResolution?
    package var pendingUI: PendingPresentation?
    package var currentOperation: OperationTransaction?
    package let scheduler = CommandScheduler()
    package var exitingToken: UUID?
    /// 业务视图以此区分同一窗口内的不同会话。延后通知，避免在撤销旧请求之前同步重入。
    public package(set) var contextGeneration = UUID() {
        didSet { notifyInjectionChange() }
    }

    func notifyInjectionChange() {
        Task { @MainActor [weak self] in
            self?.objectWillChange.send()
        }
    }
    var logSequence = 0

    public let configuration: ModoraConfiguration

    package let registeredSubApps: [ModuleDescriptor]
    /// 路由组单独列出，避免混入服务列表或子应用菜单。
    package let registeredRouteProviders: [ModuleDescriptor]
    package let registeredBizModules: [ModuleDescriptor]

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
        let registrations = RegisteredModuleTypes.shared.collect(source, factories: services)
        independentServices = registrations.services
        let items = registrations.modules
        // 每个窗口拥有独立装配表。安装函数只记录类型安全的入口，不捕获管理器。
        for item in items {
            item.install(capabilities)
        }
        modules = items
        activationCandidates = items.filter {
            $0.routeSource == nil
        }
        registeredSubApps = items.filter {
            $0.isSubApp
        }
        registeredBizModules = items.filter {
            !$0.isSubApp && $0.routeSource == nil
        }
        registeredRouteProviders = items.filter {
            $0.routeSource != nil
        }
        modulesByID = Dictionary(
            uniqueKeysWithValues: items.map {
                ($0.id, $0)
            }
        )
        registryIssues =
            types == nil ? ModoraTypeRegistry.snapshot.issues.map(ModoraError.discoveryFailed) : []
        catalog = RegistrationCatalog(
            items,
            capabilities: capabilities,
            byID: modulesByID,
            independent: independentServices
        )
        configurationIssues = registryIssues + catalog.issues
        let normalized = configuration.normalized
        self.configuration = normalized
        if case .retained(let limit) = normalized.navigation.retention {
            retainDepth = max(0, min(limit, normalized.maximumHistoryCount))
        } else {
            retainDepth = 0
        }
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

    /// 按类型查询当前管理器中的描述信息，无需构造模块或匹配类名。
    public func descriptor(for type: any ApplicationModule.Type) -> ModuleDescriptor? {
        modulesByID[ObjectIdentifier(type)]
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
        if let owner = pendingUI?.owner, owner !== currentOperation {
            owner.cancelIfAffected(by: item.id, policy: policy, graph: dependencies.graph)
        }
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

/// 只提供测试所需的值快照，不向观察者暴露模块实例、错误对象或事务控制权。
@MainActor
package protocol TestSink: AnyObject {
    func record(_ event: ModuleLifecycleEvent, _ name: String)
    func record(_ state: LifecycleSnapshot)
    func record(_ phase: DiagnosticEvent.Phase)
    func delivery() -> @MainActor (RequestEvent) -> Void
}
