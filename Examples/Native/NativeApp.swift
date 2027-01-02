// 每个场景的管理器从同一份类型记录装配能力，实例和路由目录由窗口分别持有。
import UIKit
import Combine
// 示例使用同一份业务代码验证两个 UIKit 入口。两者都导出模块、路由和服务，
// 不需要额外导入 SwiftUI 或分别声明三个功能依赖。
#if MODORA_NATIVE_PACKAGE
import ModoraUIKit
#else
import Modora
#endif

/// 提供者不持有窗口，多个窗口的服务实例互相隔离。
@MainActor
protocol TitleSource: AnyObject {
    var title: String {
        get
    }
}
@BizModule
final class TitleProvider: BizModule, TitleSource, RemoteNotificationHandling {
    static func accepts(_ event: SystemEvent) -> Bool {
        if case .remoteNotification = event {
            return true
        }
        return false
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        .newData
    }
    static var provides: [Any.Type] {
        [TitleSource.self]
    }
    let title = "Modora · UIKit"
}

// 业务契约可移入单独的接口包。调用方只依赖协议，VC 和卡片的实际类型留在实现模块内。
/// 控制器契约让调用方可直接使用 view 或将结果压入已有导航栈。
protocol WelcomeDisplaying: UIViewControllerContract {
    var greeting: String {
        get
    }
}

/// 卡片契约允许调用方直接嵌入视图。具体实现可以在 UILabel 与自定义 UIView 之间切换。
protocol CardDisplaying: UIViewContract {
    func refresh()
}
struct ShowWelcome: TypedRoute, CallbackRoute, NavigationPolicyProviding {
    // 只有公开欢迎页允许原生返回预览。会员页继续独立声明受保护策略。
    var navigationPolicy: NavigationPolicy { .standard }
    struct Callbacks {
        var onTap: ((String) -> Void)?
    }
    typealias Output = any WelcomeDisplaying
}
/// 仅会员入口需要登录。独立获取卡片、普通欢迎页和操作不受影响。
/// 会员资料不允许提前展示，离开操作交给框架先审核。
struct ShowMember: ModuleRoute, NavigationPolicyProviding {
    let title: String
    var navigationPolicy: NavigationPolicy { .protected }
}

@MainActor
private final class MemberAccess: RouteInterceptor {
    let login = RouteRequirement("member")
    var authenticated = false
    var attempts = 0
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        guard context.route is ShowMember, !authenticated else { return .allow }
        return .suspend(login)
    }

    /// 当前窗口负责展示。任务取消时 AsyncStream 结束迭代，只关闭本次创建的弹窗。
    func signIn(from navigation: UINavigationController) async throws -> Bool {
        guard navigation.presentedViewController == nil else { return false }
        attempts += 1
        let alert = UIAlertController(
            title: "共享登录",
            message: "登录后依次打开两个会员页面",
            preferredStyle: .alert
        )
        let answers = AsyncStream<Bool> { response in
            alert.addAction(
                UIAlertAction(title: "登录", style: .default) { _ in
                    response.yield(true)
                    response.finish()
                }
            )
            alert.addAction(
                UIAlertAction(title: "取消", style: .cancel) { _ in
                    response.yield(false)
                    response.finish()
                }
            )
        }
        navigation.present(alert, animated: true)
        defer { if alert.presentingViewController != nil { alert.dismiss(animated: false) } }
        for await approved in answers {
            try Task.checkCancellation()
            if approved { authenticated = true }
            return approved
        }
        throw CancellationError()
    }
}

struct MakeCard: TypedRoute {
    typealias Output = any CardDisplaying
}

// UIKit 同时使用独立页面工厂、模块服务和路由。卡片退出后不再保留页面缓存。
@Service(scope: .page)
final class WelcomeCard: UILabel, CardDisplaying {
    @Injected
    private var source: any TitleSource

    func refresh() {
        text = source.title
        accessibilityLabel = text
    }
}

/// 纯操作只接收请求，不分配页面上下文，也不修改当前导航栈。
struct ConfirmVisit: ActionRoute {
    let receive: @MainActor () -> Void
}

/// 无子应用也能注册路由。工厂只负责构造对象，框架在交给导航器前绑定控制器属性。
@RouteProvider
enum WelcomeRoutes {
    @Route
    static func confirm(_ request: ConfirmVisit) {
        request.receive()
    }

    @Route
    static func card(_ request: MakeCard, context: RouteContext) throws -> WelcomeCard {
        try context.resolve(WelcomeCard.self)
    }

    @Route
    static func member(_ request: ShowMember) -> WelcomeController {
        let page = WelcomeController()
        page.title = request.title
        return page
    }

    @Route
    static func welcome(_ request: ShowWelcome) -> WelcomeController {
        WelcomeController()
    }
}

final class WelcomeController: UIViewController, WelcomeDisplaying {
    var greeting: String {
        source.title
    }

    @Injected
    private var source: any TitleSource
    // 页面和子视图继续跳转时使用该路由器，无需跨窗口查找全局管理器。
    @Injected
    private var modoraRouter: ModuleRouter

    /// resolve 创建的独立组件没有页面订阅。离场后延迟到达的手势也不能向新页面发消息。
    @objc
    private func notifyHost() {
        guard let router = try? $modoraRouter.value(), let source = try? $source.value() else {
            return
        }
        router.emit(ShowWelcome.self, callback: \.onTap, value: source.title)
    }

    // 用可观察的启停状态代替真实摄像头，不申请权限。保留 VC 并不要求持续采集。
    private let captureStatus = UILabel()
    fileprivate let greetingLabel = UILabel()
    fileprivate private(set) var isCapturing = false
    fileprivate let request = DemoRequest()
    private var observation: AnyCancellable?
    fileprivate let spinner = UIActivityIndicatorView(style: .medium)
    fileprivate let cancelButton = UIButton(type: .system)
    fileprivate let failButton = UIButton(type: .system)
    private let errorMessage = UILabel()
    fileprivate let nextPageButton = UIButton(type: .system)

    private func setCapture(_ running: Bool) {
        guard running != isCapturing else { return }
        isCapturing = running
        captureStatus.text = running ? "模拟采集中" : "采集已暂停"
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let scene = view.window?.windowScene else { return }
        // 只观察自己的窗口。切换 Tab 或返回手势取消后，重新根据实际窗口决定是否启用。
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(resumeCapture(_:)),
            name: UIScene.didActivateNotification,
            object: scene
        )
        center.addObserver(
            self,
            selector: #selector(pauseCapture(_:)),
            name: UIScene.willDeactivateNotification,
            object: scene
        )
        setCapture(scene.activationState == .foregroundActive)
    }

    @objc
    private func resumeCapture(_ notification: Notification) { setCapture(true) }
    @objc
    private func pauseCapture(_ notification: Notification) { setCapture(false) }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification] {
            NotificationCenter.default.removeObserver(
                self,
                name: name,
                object: view.window?.windowScene
            )
        }
        setCapture(false)
        request.disappear()
    }

    @objc
    private func requestNextPage(_ sender: UIButton) {
        request.start(
            ShowWelcome(),
            router: try? $modoraRouter.value(),
            simulateFailure: sender === failButton
        )
    }

    @objc
    private func cancelRequest() {
        request.cancel()
    }

    /// 只锁定提交操作，保留取消、系统返回与其他页面的交互。失败后允许重试。
    private func render(_ state: DemoRequest.State) {
        let busy = state.isBusy
        nextPageButton.isEnabled = !busy
        failButton.isEnabled = !busy
        cancelButton.isHidden = !busy
        errorMessage.isHidden = state != .failed
        nextPageButton.setTitle(state == .failed ? "重试" : "模拟请求后打开新页", for: .normal)
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    override func loadView() {
        let label = greetingLabel
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .title2)
        label.adjustsFontForContentSizeCategory = true
        label.backgroundColor = .systemBackground
        // 容器交付后首次加载视图，此时异步 prepare 已经成功结束。
        label.isUserInteractionEnabled = true
        label.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(notifyHost))
        )
        label.text = source.title
        captureStatus.text = "采集已暂停"
        spinner.accessibilityLabel = "请求中"
        spinner.hidesWhenStopped = true
        errorMessage.text = "请求失败，请重试"
        errorMessage.textColor = .systemRed
        failButton.setTitle("模拟失败", for: .normal)
        cancelButton.setTitle("取消请求", for: .normal)
        cancelButton.addTarget(self, action: #selector(cancelRequest), for: .touchUpInside)
        for button in [nextPageButton, failButton] {
            button.addTarget(self, action: #selector(requestNextPage(_:)), for: .touchUpInside)
        }
        observation = request.$state.sink { [weak self] state in self?.render(state) }
        let stack = UIStackView(arrangedSubviews: [
            label, captureStatus, spinner, errorMessage, nextPageButton, failButton, cancelButton
        ])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        view = UIView()
        view.backgroundColor = .systemBackground
        view.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
        ])
    }
}

// 由宿主直接构造的普通 UIKit 类型。每次 make 只绑定返回对象自己的属性，
// 子视图也通过自己的构造入口获取依赖。首次访问安排在构造成功之后。
private final class TitleController: UIViewController {
    @Injected
    var source: any TitleSource

    override func viewDidLoad() {
        super.viewDidLoad()
        title = source.title
    }
}

private final class TitleCard: UILabel {
    @Injected
    var source: any TitleSource

    func refresh() {
        text = source.title
    }
}

@main
final class NativeApp: UIResponder, UIApplicationDelegate {
    private let adapter = ModoraApplicationAdapter()
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        adapter.didFinishLaunching(application)
        if ProcessInfo.processInfo.arguments.contains("--verify-modora") {
            // 合成数据仅验证系统回调桥接和聚合，无需推送权限或连接 APNs。
            adapter.remoteNotification([:]) { result in
                precondition(result == .newData)
                FileHandle.standardOutput.write(Data("PASS: process event\n".utf8))
            }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

/// 使用宿主已有的导航栈。只替换本窗口负责的页面位置，保留其他业务压入的页面。
/// 这里采用单页替换策略，返回历史仍由 Modora 管理，不额外缓存旧控制器。
@MainActor
private final class WindowNavigator: ModuleNavigator {
    // 窗口持有导航栈，导航栈持有已挂载的控制器。这里通过弱引用定位页面，避免延长其生命周期。
    weak var navigation: UINavigationController?
    weak var displayed: UIViewController?
    // 首次打开前和卸载后共用占位页，保留再次打开的入口。
    let placeholder = UIViewController()

    func navigate(_ change: ModuleNavigation) {
        guard let navigation else {
            return
        }
        var stack = navigation.viewControllers
        // 宿主已主动移除该位置时，不应抢占其他页面。
        let previous = displayed ?? placeholder
        guard
            let index = stack.firstIndex(where: {
                $0 === previous
            })
        else {
            return
        }
        // 本示例对打开和返回采用相同的替换策略。需要压栈动画时，可在这里区分 open 与 back。
        // clear 没有展示快照，此时恢复占位页，其他栈位置维持原样。
        let next = change.presentation?.page as? UIViewController
        let replacement = next ?? placeholder
        // 不重复挂载当前页，也不接管其他容器或模态转场已经持有的控制器。
        guard replacement !== previous, replacement.parent == nil,
            replacement !== navigation, replacement.presentingViewController == nil
        else {
            return
        }
        // 示例中打开、卸载按钮属于宿主，业务页面不需要依赖窗口或管理器。
        previous.navigationItem.leftBarButtonItem = nil
        previous.navigationItem.rightBarButtonItems = nil
        replacement.navigationItem.leftBarButtonItem = unloadButton
        replacement.navigationItem.rightBarButtonItems = [openButton, memberButton].compactMap {
            $0
        }
        stack[index] = replacement
        navigation.setViewControllers(stack, animated: false)
        displayed = next
    }

    var unloadButton: UIBarButtonItem?
    var openButton: UIBarButtonItem?
    var memberButton: UIBarButtonItem?
}

/// 示例模拟项目已有的导航子类。校验放在真实写入前，结果通知放在统一写入出口。
/// 普通页面无需持有管理器，已有的代理及动画逻辑可以保留。
@MainActor
private final class AppNavigationController: UINavigationController {
    weak var manager: ModoraManager?
    override func pushViewController(_ page: UIViewController, animated: Bool) {
        guard manager?.navigation.shouldPush(page, in: self) != false else { return }
        super.pushViewController(page, animated: animated)
        manager?.navigation.didChangeStack(in: self)
    }

    // 即使只删除中间页，栈顶没有变，也要在真实写入后通知。事件只触发核对，
    // 不能代替受保护页面的事前审核。实际项目也应覆盖直接赋值等其他改栈出口。
    override func setViewControllers(_ controllers: [UIViewController], animated: Bool) {
        super.setViewControllers(controllers, animated: animated)
        manager?.navigation.didChangeStack(in: self)
    }

    override func popViewController(animated: Bool) -> UIViewController? {
        guard manager?.navigation.shouldPop(in: self) != false else { return nil }
        defer { manager?.navigation.didChangeStack(in: self) }
        return super.popViewController(animated: animated)
    }
}

@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    // 通过启动参数单独验证系统栈接入。场景持有适配器，管理器只持有它的会话。
    private var startNavigation: (() -> Void)?
    private let stackAdapter: UIKitNavigationAdapter? =
        ProcessInfo.processInfo.arguments.contains("--navigation-adapter")
        ? UIKitNavigationAdapter() : nil
    // 默认展示自定义导航。通过启动参数也可运行原有容器，业务入口完全相同。
    private let navigator: WindowNavigator? =
        ProcessInfo.processInfo.arguments.contains("--default-container") ? nil : WindowNavigator()
    private lazy var modora: ModoraManager = {
        // 窗口独享导航策略。集成测试另用无窗口管理器验证跨窗口请求不会改变当前页面。
        var configuration = ModoraConfiguration()
        configuration.navigation.timing = .automatic
        // 仅系统栈适配器采用跨子应用保活，业务页面继续使用原生导航。
        configuration.navigation.retainsSubApplications = true
        configuration.navigation.retention = .retained(
            maximumDepth: configuration.navigation.maximumHistoryCount
        )
        if let stackAdapter {
            return ModoraManager(configuration: configuration, navigator: stackAdapter.session)
        }
        if let navigator {
            return ModoraManager(configuration: configuration, navigator: navigator)
        }
        return ModoraManager(configuration: configuration)
    }()

    private lazy var adapter = ModoraSceneAdapter(modora)
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) {
        guard let scene = scene as? UIWindowScene else {
            return
        }
        // 每个窗口单独安装诊断回调。示例仅记录原因分类，不输出业务错误、路由参数或用户信息。
        // 仅在调试构建观察异常。不要在回调中强捕获管理器，也不要上报用户参数。
        #if DEBUG
        modora.onDiagnosticEvent = { event in
            if let reason = event.cancellationReason {
                print(event.operationID, event.category, event.phase, reason, event.duration)
            }
        }
        #endif
        modora.onEntryValidationFailure = { _, reason in
            #if DEBUG
            switch reason {
            case .timedOut: print("进入校验超时")
            case .busy: print("上次校验尚未退出")
            case .cancelled: print("已取消进入校验")
            case .rejected: print("业务拒绝进入")
            @unknown default: break
            }
            #endif
        }
        adapter.connect(scene, options: options)
        let window = UIWindow(windowScene: scene)
        let host =
            stackAdapter == nil
            ? (navigator?.placeholder ?? ModuleHostController(modora)) : UIViewController()
        // 控件由宿主持有。即使子应用已卸载，用户也能从导航栏再次进入。
        host.title = "Modora · UIKit"
        host.view.backgroundColor = .systemBackground
        let empty = UILabel()
        empty.text = "页面已卸载，点击打开可重新注入服务"
        empty.textAlignment = .center
        empty.numberOfLines = 0
        empty.textColor = .secondaryLabel
        empty.frame = host.view.bounds
        empty.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.insertSubview(empty, at: 0)
        host.navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "卸载",
            style: .plain,
            target: self,
            action: #selector(unloadPage)
        )
        host.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "打开",
            style: .plain,
            target: self,
            action: #selector(openPage)
        )
        let navigation = AppNavigationController(rootViewController: host)
        if stackAdapter != nil { navigation.manager = modora }
        navigator?.navigation = navigation
        navigator?.unloadButton = host.navigationItem.leftBarButtonItem
        navigator?.openButton = host.navigationItem.rightBarButtonItem
        let memberButton = UIBarButtonItem(
            title: "会员",
            style: .plain,
            target: self,
            action: #selector(openMembers)
        )
        navigator?.memberButton = memberButton
        host.navigationItem.rightBarButtonItems = [
            host.navigationItem.rightBarButtonItem, memberButton
        ].compactMap { $0 }
        let access = MemberAccess()
        var options = RouteReviewOptions()
        options.order = .submissionOrder
        options.requirementRecovery = .waitUntilActive
        options.coordinate(access.login) { [weak navigation] in
            guard let navigation else { throw CancellationError() }
            return try await access.signIn(from: navigation)
        }
        modora.setRouteInterceptors([access], options: options)
        window.rootViewController = navigation
        self.window = window
        window.makeKeyAndVisible()
        // 导航控制器挂窗后才能确认归属，业务页继续使用原来的 open。
        startNavigation = { [weak self, weak scene] in
            guard let self, let scene else { return }
            Task { @MainActor in
                await self.modora.waitUntilIdle()
                navigation.view.layoutIfNeeded()
                if let stackAdapter = self.stackAdapter,
                    !stackAdapter.attach(navigation, to: self.modora)
                {
                    empty.text = "窗口未就绪，无法绑定导航"
                    return
                }
                self.start(in: scene, session: session, navigation: navigation, host: host)
            }
        }
    }
    private func start(
        in scene: UIWindowScene,
        session: UISceneSession,
        navigation: UINavigationController,
        host: UIViewController
    ) {
        openPage()
        guard ProcessInfo.processInfo.arguments.contains("--verify-modora") else {
            return
        }
        // 仅集成测试执行。检查路由结果、页面解绑和重新访问独立路由。
        Task {
            await modora.waitUntilIdle()
            precondition(
                modora.lifecycleSnapshot.hasLaunched
                    && modora.lifecycleSnapshot.connectionState.isConnected
                    && modora.lifecycleSnapshot.scene?.id == session.persistentIdentifier
            )
            guard let entry = modora.descriptor(for: WelcomeRoutes.self) else {
                preconditionFailure()
            }
            @MainActor
            func visiblePage() -> UIViewController? {
                if stackAdapter != nil {
                    return navigation.topViewController
                }
                if navigator != nil {
                    return navigation.topViewController
                }
                return host.children.first
            }
            if modora.currentPage == nil {
                FileHandle.standardOutput.write(
                    Data("Open failed: \(String(describing:modora.lastError))\n".utf8)
                )
            }
            precondition(
                modora.subApps.isEmpty && modora.instances.count == modora.bizModules.count
                    && modora.instances[ObjectIdentifier(TitleProvider.self)] != nil
            )
            precondition(visiblePage() === (modora.currentPage as? UIViewController))
            // 自定义宿主可以延迟加载视图，先触发 UIKit 的正常加载流程再检查实际文本。
            visiblePage()?.loadViewIfNeeded()
            precondition(
                (visiblePage() as? WelcomeController)?.greetingLabel.text == TitleProvider().title
            )
            // 通过真实按钮执行延迟导航。确认新页允许原生返回，保活中的来源页暂停并在恢复后重新采集。
            if stackAdapter != nil {
                guard let source = visiblePage() as? WelcomeController else {
                    preconditionFailure()
                }
                // 路由提交与 UIKit 展示回调不在同一时刻。只在验收任务等待实际状态，超时仍断言失败。
                @MainActor
                func waitForAppearance(_ page: WelcomeController) async {
                    for _ in 0..<100 where !page.isCapturing {
                        try? await Task.sleep(nanoseconds: 10_000_000)
                    }
                    precondition(page.isCapturing)
                }
                await waitForAppearance(source)
                source.nextPageButton.sendActions(for: .touchUpInside)
                guard let first = source.request.pending else { preconditionFailure() }
                source.nextPageButton.sendActions(for: .touchUpInside)
                precondition(
                    source.spinner.isAnimating && !source.nextPageButton.isEnabled
                        && !source.cancelButton.isHidden && source.request.pending == first
                )
                source.cancelButton.sendActions(for: .touchUpInside)
                precondition(
                    first.isCancelled && !source.spinner.isAnimating
                        && source.nextPageButton.isEnabled
                )
                // 在旧任务完成前重试。旧收尾不应隐藏本次进度，失败后可直接再次提交。
                source.failButton.sendActions(for: .touchUpInside)
                guard let retry = source.request.pending else { preconditionFailure() }
                await first.value
                precondition(source.spinner.isAnimating && source.request.pending == retry)
                await retry.value
                precondition(
                    source.request.state == .failed && !source.spinner.isAnimating
                        && source.nextPageButton.isEnabled && visiblePage() === source
                )
                source.nextPageButton.sendActions(for: .touchUpInside)
                guard let pending = source.request.pending else { preconditionFailure("页面任务未启动") }
                await pending.value
                await modora.waitUntilIdle()
                guard let target = visiblePage() as? WelcomeController, target !== source else {
                    preconditionFailure("延迟导航未提交")
                }
                await waitForAppearance(target)
                precondition(!source.isCapturing)
                precondition(!target.navigationItem.hidesBackButton)
                target.nextPageButton.sendActions(for: .touchUpInside)
                guard let stale = target.request.pending else { preconditionFailure() }
                // 同步点击后立即 pop 会使路由器在启动前拒绝执行。此处专门验证请求执行中离开。
                for _ in 0..<100 where target.request.state == .starting {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
                precondition(target.request.state == .loading)
                precondition(navigation.popViewController(animated: false) === target)
                await stale.value
                await waitForAppearance(source)
                for _ in 0..<100 where modora.currentPage as? UIViewController !== source {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
                await modora.waitUntilIdle()
                precondition(stale.isCancelled)
                precondition(!target.isCapturing)
                precondition(source.isCapturing)
                precondition(
                    !target.spinner.isAnimating && target.request.pending == nil
                        && !source.spinner.isAnimating && source.nextPageButton.isEnabled
                )
                precondition(
                    visiblePage() === source && modora.currentPage as? UIViewController === source
                )
            }
            // 外部可直接配置控制器、把业务卡片嵌入自己的布局。resolve 不接管宿主导航栈。
            do {
                try await verifySceneConstruction(in: scene, from: navigation)
                try await verifyComponents()
            } catch {
                preconditionFailure(error.localizedDescription)
            }
            await Task.yield()
            await modora.waitUntilIdle()
            unloadPage()
            await modora.waitUntilIdle()
            precondition(host.children.isEmpty && modora.instances.isEmpty)
            precondition(
                navigation.viewControllers.count == 1 && navigation.topViewController === host
            )
            modora.enable(entry)
            // 等待这一次导航提交，避免误用整个窗口的空闲状态判定请求是否成功。
            do {
                // 等待启用命令更新目录，再校验实际注册的显式构造依赖。
                await modora.waitUntilIdle()
                try modora.validateServiceGraph()
                let token = try await modora.openAndWait(ShowWelcome())
                precondition(token == modora.presentationID)
            } catch {
                preconditionFailure("示例重新打开失败")
            }
            precondition(
                visiblePage() != nil
                    && visiblePage() === (modora.currentPage as? UIViewController)
            )
            // 只有验收启动分支会导出真实链接后的声明名。按行输出，避免混入系统日志。
            let snapshot = ModoraTypeRegistry.snapshot
            precondition(snapshot.issues.isEmpty)
            for name in snapshot.registrationNames {
                FileHandle.standardOutput.write(Data("MODORA_REGISTRATION \(name)\n".utf8))
            }
            FileHandle.standardOutput.write(Data("PASS: Modora Swift 5 UIKit\n".utf8))
        }
    }

    /// 两个独立导航共享本窗口的登录界面。再次进入时审核器直接读取最新会话。
    @objc
    private func openMembers() {
        modora.open(ShowMember(title: "会员资料"))
        modora.open(ShowMember(title: "会员权益"))
    }

    @objc
    private func unloadPage() {
        guard let entry = modora.descriptor(for: WelcomeRoutes.self), modora.activeModuleID != nil
        else {
            return
        }
        modora.unload(entry, policy: .releaseUnused)
    }

    private func verifySceneConstruction(
        in scene: UIWindowScene,
        from navigation: UINavigationController
    ) async throws {
        let detached = UIViewController()
        do {
            _ = try await ModoraSceneAdapter.make(from: detached) {
                TitleCard()
            }
            preconditionFailure("未挂载的控制器不能构造组件")
        } catch ModoraSceneError.unattached {
            precondition(!detached.isViewLoaded)
        }

        let token = modora.presentationID
        guard
            let expected = modora.instances[ObjectIdentifier(TitleProvider.self)] as? TitleProvider
        else { preconditionFailure("当前页缺少标题服务") }
        let page = try await ModoraSceneAdapter.make(in: scene) { TitleController() }
        let card = try await ModoraSceneAdapter.make(from: navigation) { TitleCard() }
        page.value.view.addSubview(card.value)
        card.value.refresh()
        precondition(page.value.source === expected && card.value.source === expected)
        precondition(page.value.title == card.value.text)

        // 构造过程中视图被移除，旧请求不能把原窗口结果交给已离开的调用方。
        let anchor = UIView()
        navigation.view.addSubview(anchor)
        do {
            _ = try await ModoraSceneAdapter.make(from: anchor) {
                anchor.removeFromSuperview()
                return TitleCard()
            }
            preconditionFailure("不应交付已离开窗口的请求")
        } catch ModoraSceneError.unattached {}
        precondition(modora.presentationID == token)
    }

    private func verifyComponents() async throws {
        // 无需 UIWindowScene 的独立容器也隔离登录会话。宿主可在清理完成后重新启动。
        let isolated = ModoraManager(types: [TitleProvider.self])
        let previous = try await isolated.service(TitleSource.self)
        isolated.resetSession()
        await isolated.waitForCleanup()
        let current = try await isolated.service(TitleSource.self)
        precondition(previous !== current)
        // 多个外部卡片持有各自租约。批量移除一部分后，剩余组件仍可使用同一窗口的依赖。
        var cards: [MakeCard.Output] = []
        for _ in 0..<4 {
            cards.append(try await modora.resolve(MakeCard()))
        }
        cards.removeLast(2)
        await modora.waitUntilIdle()
        cards.forEach {
            $0.refresh()
        }
        precondition(
            cards.allSatisfy {
                $0.accessibilityLabel != nil
            }
        )
        cards.removeAll()
        await modora.waitUntilIdle()
        let token = modora.presentationID
        var calls = 0
        try await modora.perform(
            ConfirmVisit {
                calls += 1
            }
        )
        precondition(calls == 1 && modora.presentationID == token)
        let controller = try await modora.resolve(ShowWelcome())
        // 两次解析拥有独立页面缓存。业务可自行嵌入卡片，宿主导航状态保持不变。
        let card = try await modora.resolve(MakeCard())
        let sibling = try await modora.resolve(MakeCard())
        precondition(card !== sibling)
        card.refresh()
        controller.view.addSubview(card)
        precondition(controller.greeting == card.accessibilityLabel)
        precondition(modora.presentationID == token)
        card.removeFromSuperview()
        // 离开视图层级与对象释放是不同的时机。仍持有时可继续读取原窗口服务。
        card.refresh()
        precondition(controller.greeting == card.accessibilityLabel)
    }

    @objc
    private func openPage() {
        guard let entry = modora.descriptor(for: WelcomeRoutes.self), modora.activeModuleID == nil
        else {
            return
        }
        if modora.disabledModuleIDs.contains(entry.id) {
            modora.enable(entry)
        }
        modora.open(
            ShowWelcome(),
            callbacks: .init(onTap: { [weak self] title in
                self?.window?.rootViewController?.title = title
            })
        )
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        adapter.didEnterBackground()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        adapter.didBecomeActive()
        let start = startNavigation
        startNavigation = nil
        start?()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        adapter.willResignActive()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        startNavigation = nil
        adapter.disconnect()
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        adapter.shortcut(shortcutItem, completion: completionHandler)
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        adapter.open(contexts)
    }

    func scene(_ scene: UIScene, continue activity: NSUserActivity) {
        adapter.resume(activity)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        adapter.willEnterForeground()
    }
}
