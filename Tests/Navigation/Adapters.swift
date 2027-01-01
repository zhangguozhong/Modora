import UIKit
import SwiftUI
import ModoraRouter
import ModoraModule
@MainActor
func log(_ text: String) {
    let file = URL.documentsDirectory.appending(path: "report")
    var data = (try? Data(contentsOf: file)) ?? Data()
    data.append(Data((text + "\n").utf8))
    try! data.write(to: file)
}
@MainActor
func settle(_ ms: UInt64 = 650) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
@main
final class App: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = ProbeScene.self
        return c
    }
}
final class ProbeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) {
        try? FileManager.default.removeItem(at: URL.documentsDirectory.appending(path: "report"))
        let win = UIWindow(windowScene: scene as! UIWindowScene)
        window = win
        win.rootViewController = UIViewController()
        win.makeKeyAndVisible()
        Task { @MainActor in
            do {
                log("start")
                #if MIXED_NAVIGATION
                try await entryReentry(win)
                try await mixed(win)
                try await mixedPath(win)
                try await mixedTabs(win)
                try await edgeCases(win)
                try await legacyLifecycle(win)
                try await legacyTabs(win)
                try await lifecycleCase(win)
                try await switchEdges(win)
                try await typedOwners(win)
                try await hiddenValidation(win)
                try await removeNativeMiddle(win)
                try await repeatedVisits(win)
                #else
                for mode in ["reject", "allow", "timeout", "reset"] { try await verify(win, mode) }
                for allow in [false, true] { try await checkSwiftUI(win, allow) }
                for strict in [true, false] {
                    try await adapterStack(win, strict)
                    try await existingUIKit(win, strict)
                    try await existingSwiftUI(win, strict)
                }
                for swift in [false, true] {
                    for early in [false, true] { try await lockDuringBack(win, swift, early) }
                }
                try await samePathReturn(win)
                try await suite(win)
                #endif
                log("DONE")
            } catch { log("ERROR \(error)") }
        }
    }
}
import UIKit
import ModoraRouter
@MainActor
final class Review: RouteInterceptor {
    var calls = 0
    var pending: CheckedContinuation<RouteDecision, Never>?
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        guard case .back = context.intent else { return .allow }
        calls += 1
        return await withCheckedContinuation { pending = $0 }
    }
    func resolve(_ allow: Bool) {
        let c = pending
        pending = nil
        c?.resume(returning: allow ? .allow : .reject)
    }
}

@MainActor
final class ScreenStore {
    var close: (() -> Void)?
    var mounts = 0
    weak var label: UILabel?
}
struct PrivateLeaf: UIViewRepresentable {
    let store: ScreenStore
    func makeUIView(context: Context) -> UILabel {
        let l = UILabel()
        l.text = "private"
        store.label = l
        store.mounts += 1
        return l
    }
    func updateUIView(_ v: UILabel, context: Context) {}
}
struct Detail: View {
    let store: ScreenStore
    @Environment(\.dismiss)
    var dismiss
    var body: some View { Text("Child").onAppear { store.close = { dismiss() } } }
}
struct NativeScreen: ModuleRoute, NavigationPolicyProviding {
    let page: UIViewController
    var navigationPolicy = NavigationPolicy()
}
struct DeclarativeScreen: ModuleRoute, NavigationPolicyProviding {
    let page: AnyView
    var navigationPolicy = NavigationPolicy()
}
@RouteProvider
enum Screens {
    @Route
    static func native(_ route: NativeScreen, context: RouteContext) -> UIViewController {
        route.page
    }
    @Route
    static func declarative(_ route: DeclarativeScreen, context: RouteContext) -> AnyView {
        route.page
    }
}
@MainActor
func make(
    _ review: Review,
    nav: UIKitNavigationAdapter? = nil,
    timeout: TimeInterval = 5
) async -> ModoraManager {
    var config = ModoraConfiguration()
    config.navigation.retention = .retained(maximumDepth: 4)
    let m: ModoraManager
    if let nav {
        m = ModoraManager(types: [Screens.self], configuration: config, navigator: nav.session)
    } else {
        m = ModoraManager(
            types: [Screens.self],
            configuration: config,
            navigator: NavigationSession()
        )
    }
    var options = RouteReviewOptions()
    options.checkTimeout = timeout
    m.setRouteInterceptors([review], options: options)
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    return m
}
/// 原生控制器在栈内保持身份。受保护的返回在申请改变物理栈之前执行审核。
@MainActor
func verify(_ win: UIWindow, _ mode: String) async throws {
    let review = Review(), adapter = UIKitNavigationAdapter()
    let m = await make(review, nav: adapter, timeout: mode == "timeout" ? 0.35 : 5)
    let nav = UINavigationController(rootViewController: UIViewController())
    win.rootViewController = nav
    await settle(180)
    try check(adapter.attach(nav, to: m), "attach existing controller")
    let first = UIViewController(), last = UIViewController()
    let id = try await m.openAndWait(NativeScreen(page: first, navigationPolicy: .protected))
    let current = try await m.openAndWait(NativeScreen(page: last, navigationPolicy: .protected))
    try check(
        nav.topViewController === last && first.parent === nav && !m.navigation.shouldPop(in: nav),
        "protected physical identity"
    )
    m.goBack()
    await settle(100)
    try check(
        review.pending != nil && nav.topViewController === last && first.view.window == nil,
        "review before reveal"
    )
    if mode == "reset" { m.resetSession() }
    if mode == "timeout" { await settle(500) }
    review.resolve(mode != "reject")
    await m.waitUntilIdle()
    await settle(100)
    if mode == "allow" {
        try check(m.presentationID == id && nav.topViewController === first, "approved return")
    } else if mode == "reset" {
        try check(m.currentPage == nil && nav.viewControllers.count == 1, "reset while reviewing")
    } else {
        try check(
            m.presentationID == current && nav.topViewController === last,
            "preserved on " + mode
        )
    }
    await m.detach()
}
@MainActor
func checkSwiftUI(_ win: UIWindow, _ allow: Bool) async throws {
    let store = ScreenStore(), review = Review()
    let m = await make(review)
    win.rootViewController = UIHostingController(
        rootView: hostStack(m)
    )
    let id = try await m.openAndWait(DeclarativeScreen(page: AnyView(PrivateLeaf(store: store))))
    await settle(750)
    guard store.label?.window != nil else {
        log("FAIL SwiftUI initial")
        return
    }
    _ = try await m.openAndWait(DeclarativeScreen(page: AnyView(Detail(store: store))))
    await settle()
    for _ in 0..<100 where store.close == nil || store.label?.window != nil { await settle(20) }
    guard store.label?.window == nil, let close = store.close else {
        log(
            "FAIL SwiftUI cover visible=\(store.label?.window != nil) close=\(store.close != nil) history=\(m.navigationPathSnapshot.ids.count)"
        )
        return
    }
    close()
    await settle()
    guard review.calls == 1, store.label?.window == nil, store.mounts == 1 else {
        log("FAIL SwiftUI pending \(review.calls) \(store.mounts)")
        return
    }
    review.resolve(allow)
    await m.waitUntilIdle()
    await settle(300)
    let ok =
        allow
        ? m.presentationID == id && store.label?.window != nil
        : m.presentationID == nil && store.label?.window == nil
    log(ok ? "PASS SwiftUI \(allow)" : "FAIL SwiftUI \(allow)")
}
final class Slide: NSObject, UIViewControllerAnimatedTransitioning {
    func transitionDuration(using ctx: (any UIViewControllerContextTransitioning)?) -> TimeInterval
    { 0.24 }
    func animateTransition(using ctx: any UIViewControllerContextTransitioning) {
        let a = ctx.view(forKey: .from)!, b = ctx.view(forKey: .to)!
        ctx.containerView.insertSubview(b, belowSubview: a)
        UIView.animate(
            withDuration: 0.24,
            animations: { a.transform = CGAffineTransform(translationX: a.bounds.width, y: 0) }
        ) { _ in
            a.transform = .identity
            ctx.completeTransition(!ctx.transitionWasCancelled)
        }
    }
}

/// 测试代理仅为 UIKit 提供可控的交互进度。最终结果仍交由正式适配器判定。
@MainActor
final class Gesture: NSObject, UINavigationControllerDelegate {
    let driver = UIPercentDrivenInteractiveTransition()
    func navigationController(
        _ nav: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from: UIViewController,
        to: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        operation == .pop ? Slide() : nil
    }
    func navigationController(
        _ nav: UINavigationController,
        interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning
    ) -> (any UIViewControllerInteractiveTransitioning)? { driver }
    func navigationController(
        _ nav: UINavigationController,
        didShow controller: UIViewController,
        animated: Bool
    ) {
        bridge?.navigationController(nav, didShow: controller, animated: animated)
    }
    weak var bridge: UIKitNavigationAdapter?
    func navigationController(
        _ nav: UINavigationController,
        willShow vc: UIViewController,
        animated: Bool
    ) {
        bridge?.navigationController(nav, willShow: vc, animated: animated)
    }
}
