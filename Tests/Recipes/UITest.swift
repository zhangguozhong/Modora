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
        editor.id(editor.draft.visitID).environment(\.scenePhase, phase.value)
            .overlay { if editor.obscured { Color.black } }
    }
}

/// 测试专用代理，用系统交互驱动器模拟手势中途取消。仅在 didShow 确认选择页离栈后通知宿主。
private final class PickerTransition: NSObject, UINavigationControllerDelegate,
    UIViewControllerAnimatedTransitioning
{
    let driver = UIPercentDrivenInteractiveTransition()
    let picker: UIViewController
    var closed = false
    var completed = false
    var started = false
    init(_ picker: UIViewController) { self.picker = picker }

    func navigationController(
        _ nav: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from: UIViewController,
        to: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        operation == .pop ? self : nil
    }

    func navigationController(
        _ nav: UINavigationController,
        interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning
    ) -> (any UIViewControllerInteractiveTransitioning)? {
        driver
    }

    func transitionDuration(
        using context: (any UIViewControllerContextTransitioning)?
    ) -> TimeInterval { 0.2 }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        started = true
        let container = context.containerView
        let target = context.view(forKey: .to)!
        container.insertSubview(target, at: 0)
        UIView.animate(withDuration: transitionDuration(using: context)) {
            self.picker.view.transform = CGAffineTransform(
                translationX: container.bounds.width,
                y: 0
            )
        } completion: { _ in
            context.completeTransition(!context.transitionWasCancelled)
            self.completed = true
            self.picker.view.transform = .identity
        }
    }

    func navigationController(
        _ nav: UINavigationController,
        didShow controller: UIViewController,
        animated: Bool
    ) {
        closed = !nav.viewControllers.contains { $0 === picker }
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
    private var draft = EditorDraft()
    private var releasedVisits: [UUID] = []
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
                    "PASS UIKit tabs, detach, stale pop, interactive cancellation, SwiftUI retry, overlay, account change and release"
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
        let visit = draft.visitID
        let content = RetainedEditor(draft: draft, obscured: covered, retryID: retry) {
            [weak self] in
            guard let self else { return nil }
            self.attempts += 1
            guard self.attempts > 1 else { return nil }
            return { [weak self] in
                self?.releasedVisits.append(visit)
                self?.releases += 1
            }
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
                && other.visibleViewController?.viewIfLoaded?.window != nil
                && other.transitionCoordinator == nil
        }
        // 等待就绪只读取状态。绑定只尝试一次，避免重试掩盖首次失败。
        guard other.activate(in: manager) else { throw Failure(step: "第二栈首次绑定") }
        other.deactivate()
        tabs.selectedIndex = 0
        try await wait("切回") {
            nav.viewIfLoaded?.window != nil && tabs.transitionCoordinator == nil
                && nav.visibleViewController?.viewIfLoaded?.window != nil
                && nav.transitionCoordinator == nil
        }
        guard nav.activate(in: manager), let next = nav.bindingID else {
            throw Failure(step: "重新绑定")
        }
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
        nav.popIfCurrent(page, binding: active, isSelected: { false }) { true }
        guard nav.topViewController === page else { throw Failure(step: "未选中的自定义容器误返回") }
        // 在同一页面先取消一次真实的交互式返回，再完成正常返回。取消不得触发关闭通知。
        let gesture = PickerTransition(page)
        nav.delegate = gesture
        _ = nav.popViewController(animated: true)
        guard nav.transitionCoordinator?.isInteractive == true else {
            throw Failure(step: "交互式返回未启动")
        }
        try await wait("交互动画启动") { gesture.started }
        gesture.driver.update(0.4)
        try await wait("手势进度") { gesture.driver.percentComplete > 0 }
        gesture.driver.cancel()
        try await wait("取消返回") { gesture.completed && nav.transitionCoordinator == nil }
        guard !gesture.closed && nav.topViewController === page else {
            throw Failure(step: "取消误关闭")
        }
        nav.delegate = nil
        nav.popIfCurrent(page, binding: active, isSelected: { true }) { true }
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
        func containsDraft(_ view: UIView, _ text: String) -> Bool {
            if let field = view as? UITextField { return field.text == text }
            return view.subviews.contains { containsDraft($0, text) }
        }
        try await wait("草稿恢复") { containsDraft(rebuilt.view, "saved") }
        // 同一个 HostingController 内更换账号，不经过原生出栈。必须释放旧访问，再由新访问管理资源。
        let oldVisit = draft.visitID
        draft = EditorDraft()
        rebuilt.rootView = editor(false)
        try await wait("原位换号") {
            attempts == 5 && releases == 3 && releasedVisits.last == oldVisit
        }
        // 普通重绘不改变访问身份，重复的可用通知不能再次申请。
        rebuilt.rootView = editor(false, retry: UUID())
        try await wait("新草稿") { containsDraft(rebuilt.view, "") }
        _ = nav.popViewController(animated: false)
        try await wait("最后释放") {
            releases == 4 && releasedVisits.last == draft.visitID && attempts == 5
        }
    }
}
