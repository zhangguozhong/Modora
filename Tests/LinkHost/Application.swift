import UIKit
import ModoraDeepLink
import ModoraModule

/// 独立 UIKit 测试宿主。通过系统连接参数与热启动回调接收链接，不依赖 SwiftUI。
@main
final class LinkApplication: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = LinkScene.self
        return config
    }
}

@DeepLink("/message/:title", "/message")
struct Message: ModuleRoute { let title: String }

@RouteProvider
enum MessagePages {
    @Route
    static func page(_ route: Message) -> UIViewController {
        let controller = UIViewController()
        let label = UILabel()
        label.text = route.title
        label.textAlignment = .center
        controller.view = label
        return controller
    }
}

@MainActor
final class LinkScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let manager = ModoraManager(
        configuration: .init(navigation: .init(timing: .whenActive))
    )
    private lazy var lifecycle = ModoraSceneAdapter(manager)
    private lazy var resolver = try? DeepLinkResolver(origins: ["modora-uitest://links"])
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = ModuleHostController(manager)
        self.window = window
        lifecycle.connect(scene, options: options)
        window.makeKeyAndVisible()
        receive(options.urlContexts)
    }
    private func receive(_ contexts: Set<UIOpenURLContext>) {
        guard let resolver, let url = contexts.first?.url else { return }
        Task { @MainActor [weak self] in
            _ = try? await self?.manager.open(url, using: resolver)
        }
    }
    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        receive(contexts)
    }
    func sceneDidBecomeActive(_ scene: UIScene) { lifecycle.didBecomeActive() }
    func sceneWillResignActive(_ scene: UIScene) { lifecycle.willResignActive() }
    func sceneWillEnterForeground(_ scene: UIScene) { lifecycle.willEnterForeground() }
    func sceneDidEnterBackground(_ scene: UIScene) { lifecycle.didEnterBackground() }
    func sceneDidDisconnect(_ scene: UIScene) { lifecycle.disconnect() }
}
