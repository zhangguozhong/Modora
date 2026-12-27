import UIKit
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

struct ShowWelcome: ModuleRoute {}

@SubApp
final class WelcomeScreen: SubApplication {
    private var source: TitleSource?
    func inject(_ context: InjectionContext) throws {
        source = try context.resolve(TitleSource.self)
    }

    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(ShowWelcome.self) { (screen: WelcomeScreen, _, router) in
                screen.home(router)
            }
        ]
    }

    func home(_ router: ModuleRouter) -> UIViewController {
        let page = UIViewController()
        let label = UILabel()
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .title2)
        label.adjustsFontForContentSizeCategory = true
        label.backgroundColor = .systemBackground
        label.text = source?.title
        page.view = label
        return page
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
        guard let index = stack.firstIndex(where: { $0 === previous }) else {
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
        previous.navigationItem.rightBarButtonItem = nil
        replacement.navigationItem.leftBarButtonItem = unloadButton
        replacement.navigationItem.rightBarButtonItem = openButton
        stack[index] = replacement
        navigation.setViewControllers(stack, animated: false)
        displayed = next
    }

    var unloadButton: UIBarButtonItem?
    var openButton: UIBarButtonItem?
}

@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    // 默认展示自定义导航。通过启动参数也可运行原有容器，业务入口完全相同。
    private let navigator: WindowNavigator? =
        ProcessInfo.processInfo.arguments.contains("--default-container") ? nil : WindowNavigator()
    private lazy var modora: ModoraManager = {
        if let navigator {
            return ModoraManager(navigator: navigator)
        }
        return ModoraManager()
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
        adapter.connect(scene, options: options)
        let window = UIWindow(windowScene: scene)
        let host = navigator?.placeholder ?? ModuleHostController(modora)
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
        let navigation = UINavigationController(rootViewController: host)
        navigator?.navigation = navigation
        navigator?.unloadButton = host.navigationItem.leftBarButtonItem
        navigator?.openButton = host.navigationItem.rightBarButtonItem
        window.rootViewController = navigation
        self.window = window
        window.makeKeyAndVisible()
        openPage()
        guard ProcessInfo.processInfo.arguments.contains("--verify-modora") else {
            return
        }
        // 仅集成测试执行。检查路由结果、父子控制器解绑和直接打开首页。
        Task {
            await modora.waitUntilIdle()
            precondition(
                modora.lifecycleSnapshot.hasLaunched && modora.lifecycleSnapshot.scene != nil
            )
            guard let entry = modora.descriptor(for: WelcomeScreen.self) else {
                preconditionFailure()
            }
            @MainActor
            func visiblePage() -> UIViewController? {
                if navigator != nil {
                    return navigation.topViewController
                }
                return host.children.first
            }
            precondition(modora.instances.count == 2)
            precondition(visiblePage() === (modora.currentPage as? UIViewController))
            precondition((visiblePage()?.view as? UILabel)?.text == TitleProvider().title)
            unloadPage()
            await modora.waitUntilIdle()
            precondition(host.children.isEmpty && modora.instances.isEmpty)
            precondition(navigation.viewControllers.count == 1 && navigation.topViewController === host)
            modora.enable(entry)
            modora.open(entry)
            await modora.waitUntilIdle()
            precondition(
                visiblePage() != nil
                    && visiblePage() === (modora.currentPage as? UIViewController)
            )
            FileHandle.standardOutput.write(Data("PASS: Modora Swift 5 UIKit\n".utf8))
        }
    }

    @objc
    private func unloadPage() {
        guard let entry = modora.descriptor(for: WelcomeScreen.self), modora.activeModuleID != nil
        else {
            return
        }
        modora.unload(entry, policy: .releaseUnused)
    }

    @objc
    private func openPage() {
        guard let entry = modora.descriptor(for: WelcomeScreen.self), modora.activeModuleID == nil
        else {
            return
        }
        if modora.disabledModuleIDs.contains(entry.id) {
            modora.enable(entry)
        }
        modora.open(ShowWelcome())
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        adapter.didEnterBackground()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        adapter.didBecomeActive()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        adapter.willResignActive()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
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
