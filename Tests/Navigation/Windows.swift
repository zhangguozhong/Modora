import UIKit
import SwiftUI
import ModoraRouter
import ModoraModule
import ModoraPresentation
@MainActor
func log(_ text: String) {
    let file = URL.documentsDirectory.appending(path: "report")
    var data = (try? Data(contentsOf: file)) ?? Data()
    data.append(Data((text + "\n").utf8))
    try! data.write(to: file)
}
@MainActor
func settle(_ ms: UInt64 = 650) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
import ModoraService
@Service(scope: .application)
final class Shared {}
@Service(scope: .scene)
final class WindowValue {}
@main
final class Host: UIResponder, UIApplicationDelegate {
    func application(
        _ app: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = Window.self
        return c
    }
}
final class Window: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    static let context = ApplicationContext()
    static var windows = [Window]()
    static var configuration: ModoraConfiguration {
        var c = ModoraConfiguration()
        c.navigation.retention = .retained(maximumDepth: 5)
        return c
    }
    let navigation = UINavigationController(rootViewController: UIViewController())
    let bridgeSession = NavigationSession()
    lazy var bridge = UIKitNavigationAdapter(bridgeSession)
    lazy var m = ModoraManager(
        types: [Shared.self, WindowValue.self, Screens.self, ExtraRoutes.self],
        configuration: Window.configuration,
        applicationContext: Window.context,
        navigator: bridgeSession
    )
    var events = 0
    let gate = WindowGate()
    var original: ModuleRouter?
    var oldReceipt: UUID?
    var shared: Shared?
    var local: WindowValue?
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) {
        window = UIWindow(windowScene: scene as! UIWindowScene)
        window?.rootViewController = navigation
        window?.makeKeyAndVisible()
        if Self.windows.isEmpty {
            try? FileManager.default.removeItem(
                at: URL.documentsDirectory.appending(path: "report")
            )
        }
        Self.windows.append(self)
        m.connect(SceneContext(id: session.persistentIdentifier))
        log("connected \(Self.windows.count) multi=\(UIApplication.shared.supportsMultipleScenes)")
        Task { @MainActor [self] in
            do {
                await m.waitUntilIdle()
                for _ in 0..<300 where m.sceneActivationState != .foregroundActive {
                    await settle(20)
                }
                await settle(350)
                guard bridge.attach(navigation, to: m) else {
                    log("ERROR window attach")
                    return
                }
                log(
                    "active=\(m.sceneActivationState) proof=\(m.permitsHostAction) top=\(navigation.topViewController?.viewIfLoaded?.window === window)"
                )
                _ = try await m.open(Edit()) { [weak self] _ in self?.events += 1 }.value()
                let originalID = m.presentationID
                let child = UIViewController()
                navigation.pushViewController(child, animated: false)
                await settle(140)
                _ = try await m.openAndWait(Extra())
                guard navigation.viewControllers.count == 4, navigation.viewControllers[2] === child
                else {
                    log("ERROR mixed window push")
                    return
                }
                navigation.popViewController(animated: false)
                m.navigation.didChangeStack(in: navigation)
                await settle(280)
                await m.waitUntilIdle()
                guard navigation.topViewController === child, m.presentationID == originalID,
                    m.currentRouter?.task({}) == nil
                else {
                    log(
                        "ERROR mixed window restore count=\(navigation.viewControllers.count) top=\(navigation.topViewController === child) id=\(m.presentationID == originalID) proof=\(m.permitsHostAction) retained=\(m.retainedPresentations.count) error=\(String(describing:m.lastError))"
                    )
                    return
                }
                navigation.popViewController(animated: false)
                await settle(180)
                log("PASS mixed window restore \(Self.windows.count)")
                if Self.windows.count == 1 {
                    // 第二个场景可能使第一个窗口进入后台，必须在 A 仍活跃时发起返回。
                    shared = try await m.service(Shared.self)
                    local = try await m.service(WindowValue.self)
                    original = m.currentRouter
                    _ = try await m.openAndWait(Edit(id: 2))
                    m.setRouteInterceptors([gate])
                    m.setNavigationFallback { _ in Edit(id: 31) }
                    oldReceipt = m.navigationReceipt
                    guard navigation.viewControllers.count == 3 else {
                        log("ERROR initial stack")
                        return
                    }
                    navigation.popViewController(animated: false)
                    m.navigation.didChangeStack(in: navigation)
                    for _ in 0..<300 where gate.held == nil { await settle(10) }
                    guard gate.held != nil else {
                        log("ERROR no fallback")
                        return
                    }
                    log("PASS window A awaits fallback")
                    UIApplication.shared.requestSceneSessionActivation(
                        nil,
                        userActivity: NSUserActivity(activityType: "local.modora.second"),
                        options: nil
                    ) { log("ERROR \($0)") }
                } else if Self.windows.count == 2 {
                    try await Self.check()
                }
            } catch { log("ERROR \(error)") }
        }
    }
    func sceneDidBecomeActive(_ scene: UIScene) { m.transition(to: .foregroundActive) }
    func sceneDidEnterBackground(_ scene: UIScene) { m.transition(to: .background) }
    func sceneDidDisconnect(_ scene: UIScene) { m.disconnect() }
    static func check() async throws {
        let a = windows[0], b = windows[1]
        let x = a.m, y = b.m
        guard a.window?.windowScene !== b.window?.windowScene,
            x.applicationContext === y.applicationContext
        else {
            log("FAIL scene")
            return
        }
        let shared = a.shared, other = try await y.service(Shared.self)
        let one = a.local, two = try await y.service(WindowValue.self)
        guard shared === other, one != nil, one !== two else {
            log("FAIL service")
            return
        }
        let old = a.original!, keep = y.currentRouter!
        guard !old.emit(Edit.self, value: "x"), keep.emit(Edit.self, value: "y") else {
            log("FAIL callback")
            return
        }
        let gate = a.gate
        let receipt = y.navigationReceipt
        y.confirmNavigationDismissal(a.oldReceipt!)
        guard y.navigationReceipt == receipt, b.navigation.viewControllers.count == 2 else {
            log("ERROR foreign receipt")
            return
        }
        guard gate.held != nil, x.currentPage == nil,
            keep.emit(Edit.self, value: "while A is recovering")
        else {
            log(
                "FAIL cross window pending held=\(gate.held != nil) page=\(x.currentPage != nil) attempts=\(gate.attempts) frame=\(a.bridgeSession.frame?.ids.count ?? -1) receipt=\(x.navigationReceipt != nil)"
            )
            return
        }
        a.bridge.close()
        gate.held?.resume(returning: .allow)
        gate.held = nil
        await x.waitUntilIdle()
        let sameScene = try await x.service(WindowValue.self)
        guard sameScene === one, a.navigation.viewControllers.count == 1,
            b.navigation.viewControllers.count == 2,
            x.currentPage == nil, gate.attempts == 1
        else {
            log("FAIL fallback after close")
            return
        }
        log("PASS iPad late fallback revoked and other window unaffected")
        await x.waitUntilIdle()
        x.disconnect()
        await x.waitUntilIdle()
        let still = try await y.service(Shared.self),
            existing = try await y.service(WindowValue.self)
        guard !old.emit(Edit.self, value: "stale"), keep.emit(Edit.self, value: "b"),
            still === shared, existing === two, a.events == 0, b.events == 3
        else {
            log("FAIL isolation")
            return
        }
        log(
            "PASS 4 two UIWindowScenes, same application instance, distinct scene services, A segment close and disconnect isolated from B"
        )
        log("DONE")
    }
}

struct Edit: CallbackRoute, NavigationPolicyProviding {
    var navigationPolicy: NavigationPolicy { .standard }
    var id = 0
    typealias Callbacks = (String) -> Void
}
@RouteProvider
enum Screens {
    @Route
    static func edit(_ route: Edit, context: RouteContext) -> UIViewController {
        UIViewController()
    }
}

@MainActor
final class WindowGate: RouteInterceptor {
    var attempts = 0
    var held: CheckedContinuation<RouteDecision, Never>?
    func intercept(_ c: RouteInterceptionContext) async throws -> RouteDecision {
        if case .back = c.intent { return .reject }
        attempts += 1
        return await withCheckedContinuation { held = $0 }
    }
}

struct Extra: ModuleRoute, NavigationPolicyProviding {
    var navigationPolicy: NavigationPolicy { .standard }
}
@RouteProvider
enum ExtraRoutes {
    @Route
    static func view(_ route: Extra) -> UIViewController { UIViewController() }
}
