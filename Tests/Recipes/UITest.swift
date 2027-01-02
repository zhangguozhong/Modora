import Modora
import SwiftUI
import UIKit

@main
final class RecipeApp: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = RecipeScene.self
        return config
    }
}

/// UIKit 入口只转发当前窗口的场景变化，不读取全局应用状态。
@MainActor
private final class WindowPhase: ObservableObject {
    @Published
    var value: ScenePhase = .inactive
}

private struct WindowEditor: View {
    @ObservedObject
    var phase: WindowPhase
    let editor: RetainedEditor

    var body: some View {
        editor.environment(\.scenePhase, phase.value)
            .overlay { if editor.obscured { Color.black } }
    }
}

final class RecipeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let manager = ModoraManager(types: [])
    private lazy var adapter = ModoraSceneAdapter(manager)
    private let phase = WindowPhase()
    func sceneDidBecomeActive(_ scene: UIScene) {
        adapter.didBecomeActive()
        phase.value = .active
    }
    func sceneWillResignActive(_ scene: UIScene) {
        phase.value = .inactive
        adapter.willResignActive()
    }
    func sceneDidEnterBackground(_ scene: UIScene) {
        phase.value = .background
        adapter.didEnterBackground()
    }
    func sceneDidDisconnect(_ scene: UIScene) {
        nav.deactivate()
        other.deactivate()
        adapter.disconnect()
    }
    func sceneWillEnterForeground(_ scene: UIScene) { adapter.willEnterForeground() }
    private let nav = HostNavigation(rootViewController: UIViewController())
    private let other = HostNavigation(rootViewController: UIViewController())
    private let tabs = UITabBarController()
    private let draft = EditorDraft()
    private var attempts = 0
    private var releases = 0

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) {
        guard let scene = scene as? UIWindowScene else { return }
        adapter.connect(scene, options: options)
        tabs.viewControllers = [nav, other]
        window = UIWindow(windowScene: scene)
        window?.rootViewController = tabs
        window?.makeKeyAndVisible()
        Task {
            let result: String
            do {
                try await verify()
                result =
                    "PASS UIKit tabs, detach, stale pop, SwiftUI retry, overlay, remount and release"
            } catch {
                result = "FAIL \(error) attempts=\(attempts) releases=\(releases)"
            }
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? (result + "\n").write(
                to: url.appendingPathComponent("result"),
                atomically: true,
                encoding: .utf8
            )
        }
    }

    private struct Failure: Error { let step: String }

    /// 等待真实挂窗与布局条件，避免使用固定的动画时长作为断言依据。
    private func wait(_ step: String, _ ready: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        while !ready() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure(step: step) }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func editor(_ covered: Bool, retry: UUID? = nil) -> some View {
        // UIKit 宿主通过实际场景状态桥接 SwiftUI 环境，避免独立 HostingController 默认 inactive。

        // 模拟其他窗口首次占用资源。视图的挂载、遮罩状态传递及消失均由实际宿主驱动。
        let content = RetainedEditor(draft: draft, obscured: covered, retryID: retry) {
            [weak self] in
            guard let self else { return nil }
            self.attempts += 1
            guard self.attempts > 1 else { return nil }
            return { [weak self] in self?.releases += 1 }
        }
        return WindowEditor(phase: phase, editor: content)
    }

    private func verify() async throws {
        try await wait("挂窗") {
            window?.windowScene?.activationState == .foregroundActive
                && nav.viewIfLoaded?.window != nil
        }
        await manager.waitUntilIdle()
        guard nav.activate(in: manager), let old = nav.bindingID else {
            throw Failure(step: "首次绑定")
        }
        let page = UIViewController()
        nav.pushViewController(page, animated: false)
        try await wait("原生入栈") { self.nav.visibleViewController === page }
        nav.deactivate()
        tabs.selectedIndex = 1
        try await wait("切出") {
            other.viewIfLoaded?.window != nil && tabs.transitionCoordinator == nil
                && other.activate(in: manager)
        }
        other.deactivate()
        tabs.selectedIndex = 0
        try await wait("切回") {
            nav.viewIfLoaded?.window != nil && tabs.transitionCoordinator == nil
                && nav.activate(in: manager)
        }
        guard let next = nav.bindingID else { throw Failure(step: "重新绑定") }
        nav.popIfCurrent(page, binding: old) { true }
        guard nav.topViewController === page else { throw Failure(step: "旧 Tab 误返回") }
        nav.deactivate()
        await manager.detach()
        nav.popIfCurrent(page, binding: next) { true }
        guard nav.topViewController === page, nav.activate(in: manager), let active = nav.bindingID
        else {
            throw Failure(step: "解绑后误返回")
        }
        nav.popIfCurrent(page, binding: active) { false }
        guard nav.topViewController === page else { throw Failure(step: "旧业务请求误返回") }
        nav.popIfCurrent(page, binding: active) { true }
        try await wait("合法返回") {
            nav.topViewController !== page && nav.transitionCoordinator == nil
        }
        draft.text = "saved"
        let host = UIHostingController(rootView: editor(false))
        nav.pushViewController(host, animated: false)
        try await wait("SwiftUI 页面挂窗") {
            nav.topViewController === host && host.viewIfLoaded?.window != nil
        }
        try await wait("首次占用") { attempts == 1 }
        let retry = UUID()
        host.rootView = editor(false, retry: retry)
        try await wait("重试") { attempts == 2 }
        host.rootView = editor(true, retry: retry)
        try await wait("遮挡释放") { releases == 1 }
        host.rootView = editor(false, retry: retry)
        try await wait("再次可见") { attempts == 3 }
        _ = nav.popViewController(animated: false)
        try await wait("退出释放") { releases == 2 }
        let rebuilt = UIHostingController(rootView: editor(false))
        nav.pushViewController(rebuilt, animated: false)
        try await wait("重建") { attempts == 4 && rebuilt.view.window != nil }
        // 读取实际文本控件，避免只验证测试模型自身。
        func containsDraft(_ view: UIView) -> Bool {
            if let field = view as? UITextField { return field.text == "saved" }
            return view.subviews.contains(where: containsDraft)
        }
        try await wait("草稿恢复") { containsDraft(rebuilt.view) }
        _ = nav.popViewController(animated: false)
        try await wait("最后释放") { releases == 3 }
    }
}
