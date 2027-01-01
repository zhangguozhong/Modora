import SwiftUI
import UIKit
import ModoraPresentation
import ModoraRouter
import ModoraService

/// 每个访问持有一份编辑状态。只用弱引用观察释放，探针不能改变被测对象的存活时间。
@Service(scope: .page)
@MainActor
final class VisitDraft: ObservableObject {
    @Published
    var text = ""
    var appearances: [String] = []
}

struct EditVisit: ModuleRoute, NavigationPolicyProviding {
    var navigationPolicy: NavigationPolicy { .requiresReview }
    let inspect: @MainActor (VisitDraft) -> Void
}

@MainActor
struct VisitEditor: View {
    @ObservedObject
    var model: VisitDraft
    var body: some View {
        TextField("draft", text: $model.text)
            .onAppear { model.appearances.append(model.text) }
    }
}

@MainActor
func visitModels(_ window: UIWindow) async throws {
    let store = Store()
    let adapter = SwiftUINavigationAdapter<Node>(
        read: { store.items },
        write: { store.put($0) },
        embed: Node.visit,
        extract: {
            if case .visit(let id) = $0 { return id }
            return nil
        }
    )
    var config = ModoraConfiguration()
    config.navigation.retention = .retained(maximumDepth: config.navigation.maximumHistoryCount)
    let m = ModoraManager(
        types: [Pages.self, VisitDraft.self],
        configuration: config,
        navigator: adapter.session
    )
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    guard adapter.attach(m) else { throw CancellationError() }
    weak var first: VisitDraft?
    weak var second: VisitDraft?
    var guarded = false
    store.during = { guarded = adapter.controlled }
    let id = try await m.openAndWait(EditVisit { first = $0 })
    // 真正拆掉再创建 SwiftUI 宿主。只把访问标识传给新宿主，不把旧视图或模型传回去。
    for mount in 1...2 {
        window.rootViewController = UIHostingController(rootView: ModoraPageView(m, id: id))
        for _ in 0..<100 where first?.appearances.count != mount { await settle(10) }
        if mount == 1 { first?.text = "draft" }
        window.rootViewController = UIViewController()
        await settle(100)
    }
    check(first?.appearances == ["", "draft"], "SwiftUI remount reads visit draft")
    check(guarded && adapter.controlled, "review policy before host setter")
    store.mode = "drop"
    let denied = try? await m.openAndWait(EditVisit { second = $0 })
    check(
        denied == nil && second == nil && first?.text == "draft",
        "failed presentation releases only candidate model"
    )
    store.mode = "ok"
    _ = try await m.openAndWait(EditVisit { second = $0 })
    check(first !== second && second?.text == "", "two visits have isolated drafts")
    m.goBack()
    await m.waitUntilIdle()
    check(
        m.presentationID == id && first?.text == "draft" && second == nil
            && (m.currentPage as? VisitEditor)?.model === first,
        "restore original draft after cover"
    )
    adapter.close()
    await m.waitUntilIdle()
    for _ in 0..<100 where first != nil { await settle(10) }
    check(first == nil, "exit releases last visit model")
}

/// 代理不转发、也没有常驻主循环观察器。静默改栈后只给一次生命周期信号。
@MainActor
func hostSignals(_ window: UIWindow) async throws {
    for signal in [
        UIApplication.didReceiveMemoryWarningNotification, UIScene.willEnterForegroundNotification
    ] {
        let root = UIViewController()
        let nav = AppNav(rootViewController: root)
        let delegate = HostDelegate()
        nav.delegate = delegate
        window.rootViewController = nav
        await settle(200)
        let m = await makeManager(NavigationSession())
        nav.modora = m
        guard m.attach(nav, synchronization: .hostEvents) else { throw CancellationError() }
        m.navigationAttachment?.animate = false
        var releases = 0
        _ = try await m.openAndWait(Visit(release: { releases += 1 }))
        await settle(100)
        nav.setViewControllers([root], animated: false)
        await settle(80)
        check(releases == 0, "silent stack before signal")
        let object: AnyObject? =
            signal == UIApplication.didReceiveMemoryWarningNotification ? nil : window.windowScene
        for _ in 0..<3 { NotificationCenter.default.post(name: signal, object: object) }
        for _ in 0..<100 where releases == 0 { await settle(10) }
        await m.waitUntilIdle()
        check(
            releases == 1 && m.currentPage == nil && nav.delegate === delegate,
            "coalesced recovery " + signal.rawValue
        )
        var locked = false
        nav.afterPush = { [weak nav] in
            locked =
                nav?.topViewController?.navigationItem.hidesBackButton == true
                && nav?.interactivePopGestureRecognizer?.isEnabled == false
        }
        // 默认策略允许离开，但不允许当前内容在下一页的原生返回预览中暴露。
        // 不依赖 didShow，直接在 push 返回时检查原生手势和按钮。
        _ = try await m.openAndWait(Visit(navigationPolicy: NavigationPolicy()))
        locked = false
        _ = try await m.openAndWait(Visit())
        check(locked, "protected predecessor locked before push returns")
        m.resetSession()
        await m.waitUntilIdle()
        await settle(100)
        locked = false
        _ = try await m.openAndWait(Visit(navigationPolicy: .requiresReview))
        check(
            locked && nav.popViewController(animated: false) == nil,
            "controlled before push returns"
        )
        guard let old = nav.topViewController else { throw CancellationError() }
        await m.detach()
        check(
            !m.navigation.shouldPush(old, in: nav)
                && m.navigation.shouldPush(UIViewController(), in: nav),
            "detached gate rejects retired instance only"
        )
    }
}
