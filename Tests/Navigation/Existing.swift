import UIKit
import SwiftUI
import ModoraRouter

// 代理归宿主。只有自己管理的栈段参加映射，不把系统菜单返回误解为单层返回。
@MainActor
final class ExistingDelegate: NSObject, UINavigationControllerDelegate {
    weak var manager: ModoraManager?
    var ids = [ObjectIdentifier: UUID]()
    var snapshot: NavigationPathSnapshot?
    var calls = 0
    func navigationController(
        _ n: UINavigationController,
        didShow vc: UIViewController,
        animated: Bool
    ) {
        guard let r = snapshot, let target = ids[ObjectIdentifier(vc)] else { return }
        calls += 1
        snapshot = nil
        if let manager { r.confirmReturn(to: target, in: manager) }
    }
}
@MainActor
func existingUIKit(_ win: UIWindow, _ strict: Bool) async throws {
    let review = Review(), m = await makeCustom(review)
    let owner = ExistingDelegate(), nav = UINavigationController()
    owner.manager = m
    nav.delegate = owner
    let parent = UIViewController(), prefix = UIViewController(),
        outside = UINavigationController(rootViewController: prefix)
    parent.navigationItem.hidesBackButton = true
    outside.pushViewController(parent, animated: false)
    outside.interactivePopGestureRecognizer?.isEnabled = false
    win.rootViewController = outside
    parent.addChild(nav)
    nav.view.frame = parent.view.bounds
    parent.view.addSubview(nav.view)
    nav.didMove(toParent: parent)
    let secret = UIViewController(), middle = UIViewController(), top = UIViewController()
    let a = try await m.openAndWait(NativeScreen(page: secret))
    let b = try await m.openAndWait(
        NativeScreen(page: middle, navigationPolicy: strict ? .requiresReview : .standard)
    )
    _ = try await m.openAndWait(NativeScreen(page: top, navigationPolicy: .standard))
    let shell = UIViewController(), preview = UILabel()
    preview.text = "public preview"
    preview.isAccessibilityElement = false
    preview.isUserInteractionEnabled = false
    let card = UIViewController()
    card.view.addSubview(preview)
    // 有不可跨越的离开约束时使用单位置展示，不产生可跳过审核的后退历史。
    nav.setViewControllers(m.allowsNativeBack ? [shell, card, top] : [top], animated: false)
    await settle(250)
    owner.ids = [ObjectIdentifier(shell): a, ObjectIdentifier(card): b]
    owner.snapshot = m.navigationPathSnapshot
    if strict {
        guard nav.popToRootViewController(animated: true)?.isEmpty != false,
            nav.viewControllers.count == 1
        else {
            log("FAIL native bypass")
            return
        }
        m.setBackHandler { $0.sourceID != b }
        m.popToRoot()
        // 同步离开检查拒绝后，不应再触发异步登录或目标审核。
        await m.waitUntilIdle()
        guard review.calls == 0 else {
            log("FAIL unnecessary review")
            return
        }
        guard nav.topViewController === top, m.currentPage as? UIViewController === top,
            owner.calls == 0
        else {
            log("FAIL UIKit strict")
            return
        }
    } else {
        guard !m.allowsNativeBack(to: a, protectingContent: false),
            m.allowsNativeBack(to: b, protectingContent: false)
        else {
            log("FAIL mixed security")
            return
        }
        guard nav.popToRootViewController(animated: true)?.count == 2 else {
            log("FAIL pop depth")
            return
        }
        await settle(700)
        guard owner.calls == 1, review.calls == 1, secret.viewIfLoaded?.window == nil,
            m.presentationID != a
        else {
            log("FAIL UIKit pending")
            return
        }
        review.resolve(true)
        await m.waitUntilIdle()
        guard m.presentationID == a, !m.canGoBack else {
            log("FAIL UIKit destination")
            return
        }
        nav.setViewControllers([secret], animated: false)
        await settle(100)
        guard secret.view.window != nil, nav.delegate === owner else {
            log("FAIL UIKit owner")
            return
        }
    }
    guard outside.viewControllers.first === prefix, outside.topViewController === parent else {
        log("FAIL foreign prefix")
        return
    }
    log("PASS existing UIKit delegate strict=\(strict)")
}
@MainActor
final class HostPath: ObservableObject {
    @Published
    var ids = [UUID]()
    var snapshot: NavigationPathSnapshot?
    var pops = 0
    func change(_ next: [UUID], _ m: ModoraManager, _ root: UUID) {
        guard next.count < ids.count, ids.starts(with: next), let r = snapshot else { return }
        ids = next
        snapshot = nil
        pops += 1
        r.confirmReturn(to: next.last ?? root, in: m)
    }
}
@MainActor
struct ExistingStack: View {
    @ObservedObject
    var state: HostPath
    @ObservedObject
    var m: ModoraManager
    let a: UUID
    let b: UUID
    let strict: Bool
    var body: some View {
        NavigationStack(path: Binding(get: { state.ids }, set: { state.change($0, m, a) })) {
            Group {
                if strict || m.presentationID == a {
                    if let id = m.presentationID { ModoraPageView(m, id: id) }
                } else {
                    Color.clear.accessibilityHidden(true).allowsHitTesting(false)
                }
            }.navigationDestination(for: UUID.self) { id in
                if id == m.presentationID {
                    ModoraPageView(m, id: id)
                } else if id == b {
                    Text("public preview").accessibilityHidden(true).allowsHitTesting(false)
                } else {
                    Color.clear
                }
            }
        }
    }
}
@MainActor
func existingSwiftUI(_ win: UIWindow, _ strict: Bool) async throws {
    let review = Review(), m = await makeCustom(review), state = HostPath()
    let secret = ScreenStore(), middle = ScreenStore(), top = ScreenStore()
    let a = try await m.openAndWait(DeclarativeScreen(page: AnyView(PrivateLeaf(store: secret))))
    let b = try await m.openAndWait(
        DeclarativeScreen(
            page: AnyView(PrivateLeaf(store: middle)),
            navigationPolicy: strict ? .requiresReview : .standard
        )
    )
    let c = try await m.openAndWait(
        DeclarativeScreen(page: AnyView(Detail(store: top)), navigationPolicy: .standard)
    )
    state.ids = m.allowsNativeBack ? [b, c] : []
    state.snapshot = m.navigationPathSnapshot
    win.rootViewController = UIHostingController(
        rootView: ExistingStack(state: state, m: m, a: a, b: b, strict: strict)
    )
    await settle(800)
    guard top.close != nil, secret.mounts == 0, middle.mounts == 0 else {
        log("FAIL SwiftUI attach \(strict) \(secret.mounts) \(middle.mounts)")
        return
    }
    if strict {
        top.close?()
        await settle(300)
        guard state.ids.isEmpty, state.pops == 0, m.presentationID == c else {
            log("FAIL SwiftUI bypass")
            return
        }
        m.setBackHandler { $0.sourceID != b }
        m.popToRoot()
    } else {
        // 现有宿主批量修改自己的路径，经同一个写入入口确认目标。
        state.change([], m, a)
    }
    await settle(900)
    guard secret.mounts == 0, middle.mounts == 0, review.calls == (strict ? 0 : 1) else {
        log("FAIL SwiftUI early mount")
        return
    }
    review.resolve(true)
    await m.waitUntilIdle()
    await settle(450)
    guard m.presentationID == (strict ? c : a), secret.mounts == (strict ? 0 : 1),
        middle.mounts == 0
    else {
        log("FAIL SwiftUI final")
        return
    }
    log("PASS existing SwiftUI path strict=\(strict)")
}

@MainActor
func adapterStack(_ win: UIWindow, _ strict: Bool) async throws {
    let nav = UINavigationController(rootViewController: UIViewController())
    win.rootViewController = nav
    await settle(180)
    let adapter = UIKitNavigationAdapter(), review = Review()
    let m = await make(review, nav: adapter)
    try check(adapter.attach(nav, to: m), "multi-level host")
    let a = UIViewController(), c = UIViewController()
    let root = try await m.openAndWait(NativeScreen(page: a, navigationPolicy: .standard))
    _ = try await m.openAndWait(
        NativeScreen(
            page: UIViewController(),
            navigationPolicy: strict ? .requiresReview : .standard
        )
    )
    _ = try await m.openAndWait(NativeScreen(page: c, navigationPolicy: .standard))
    try check(
        nav.viewControllers.count == 4 && m.navigation.shouldPop(to: a, in: nav) != strict,
        "multi-level permission"
    )
    if !strict {
        let gesture = Gesture()
        gesture.bridge = adapter
        nav.delegate = gesture
        let receipt = m.navigationReceipt
        nav.popViewController(animated: true)
        gesture.driver.update(0.55)
        await settle(120)
        gesture.driver.cancel()
        await settle(500)
        nav.delegate = adapter
        try check(
            nav.topViewController === c && review.calls == 0 && m.navigationReceipt == receipt,
            "interactive cancellation"
        )
    }
    m.popTo(root)
    await settle(100)
    try check(review.pending != nil && nav.topViewController === c, "multi-level review")
    review.resolve(true)
    await m.waitUntilIdle()
    try check(nav.topViewController === a && m.presentationID == root, "restore original instance")
    await m.detach()
}
struct TrackedTop: View {
    let store: ScreenStore
    @Environment(\.dismiss)
    var dismiss
    var body: some View { PrivateLeaf(store: store).onAppear { store.close = { dismiss() } } }
}
@MainActor
func lockDuringBack(_ win: UIWindow, _ swift: Bool, _ early: Bool = false) async throws {
    let review = Review(), secret = ScreenStore(), top = ScreenStore()
    let nav = UINavigationController(rootViewController: UIViewController()),
        adapter = UIKitNavigationAdapter(),
        first = UIViewController(), last = UIViewController()
    let m = await make(review, nav: swift ? nil : adapter)
    defer { withExtendedLifetime(adapter) {} }
    if swift {
        win.rootViewController = UIHostingController(
            rootView: hostStack(m)
        )
        await settle(220)
        _ = try await m.openAndWait(DeclarativeScreen(page: AnyView(PrivateLeaf(store: secret))))
        await settle(800)
        _ = try await m.openAndWait(DeclarativeScreen(page: AnyView(TrackedTop(store: top))))
        await settle(900)
        guard let close = top.close, top.label?.window != nil else {
            log("FAIL no top")
            return
        }
        close()
    } else {
        win.rootViewController = nav
        await settle(180)
        try check(adapter.attach(nav, to: m), "host bound")
        _ = try await m.openAndWait(NativeScreen(page: first, navigationPolicy: .standard))
        _ = try await m.openAndWait(
            NativeScreen(page: UIViewController(), navigationPolicy: .standard)
        )
        _ = try await m.openAndWait(NativeScreen(page: last, navigationPolicy: .standard))
        await settle(240)
        nav.popToViewController(first, animated: true)
    }
    if early {
        await settle(60)
        m.setBackHandler { _ in false }
    }
    await settle(680)
    // UIKit 的 didShow 可能晚于策略收紧。此时必须在调用异步审核之前拒绝。
    // SwiftUI 17 的 dismiss 可在权限收紧之后才写到 Binding。被写前拒绝时，
    // 原页和回执必须仍有效，敏感目标不应重挂；放开限制后仍可以主动返回。
    if swift && early && review.calls == 0 && m.currentPage != nil {
        await settle(550)
        try check(
            m.navigationReceipt != nil && top.label?.window != nil && secret.label?.window == nil
                && secret.mounts == 1,
            "late dismiss denied before mutation"
        )
        m.setBackHandler(nil)
        m.setRouteInterceptors([])
        m.goBack()
        await m.waitUntilIdle()
        try check(
            m.retainedPresentations.isEmpty && m.currentPage != nil,
            "retry after late dismissal"
        )
        return
    }
    let rejectedBeforeReview = early && review.calls == 0 && m.currentPage == nil
    guard review.pending != nil || rejectedBeforeReview else {
        log("FAIL lost receipt \(swift) \(early)")
        return
    }
    if !early { m.setBackHandler { _ in false } }
    await settle(600)
    if swift {
        log(
            "measure early=\(early) old=\(top.mounts) oldVisible=\(top.label?.window != nil) target=\(secret.mounts) targetVisible=\(secret.label?.window != nil)"
        )
    }
    let sealed =
        swift
        ? top.label?.window == nil && secret.label?.window == nil && top.mounts == 1
        // 这里显式声明为公开目标，系统可提前显示它，但审核完成前没有页面操作权限。
        : last.view.window == nil && m.navigationReceipt == nil && m.currentRouter?.task({}) == nil
    review.resolve(true)
    await m.waitUntilIdle()
    await settle(320)
    let ok = sealed && m.currentPage == nil && review.calls == (rejectedBeforeReview ? 0 : 1)
    log(
        "\(ok ? "PASS":"FAIL") lock pending swift=\(swift) early=\(early) sealed=\(sealed) count=\(review.calls)"
    )
}

/// 让 SwiftUI 在同一轮更新中只看到相同的 A、B 路径。恢复 B 的令牌不变，
/// 但系统 dismiss 必须持有新的激活回执。只在真正的手势阶段安装异步拦截器。
@MainActor
func samePathReturn(_ window: UIWindow) async throws {
    let review = Review()
    let m = await make(review)
    m.setRouteInterceptors([])
    let top = ScreenStore()
    window.rootViewController = UIHostingController(
        rootView: hostStack(m)
    )
    await settle(220)
    let root = try await m.openAndWait(DeclarativeScreen(page: AnyView(Text("Root"))))
    await settle(800)
    _ = try await m.openAndWait(DeclarativeScreen(page: AnyView(TrackedTop(store: top))))
    await settle(900)
    let before = m.navigationPathSnapshot
    m.open(DeclarativeScreen(page: AnyView(Text("Temporary"))))
    m.goBack()
    await m.waitUntilIdle()
    await settle(600)
    for _ in 0..<100 where top.label?.window == nil { await settle(20) }
    let after = m.navigationPathSnapshot
    guard before.ids == after.ids, before.receipt != after.receipt,
        let close = top.close, top.label?.window != nil
    else {
        log(
            "FAIL SwiftUI same path restore ids=\(before.ids==after.ids) receipt=\(before.receipt != after.receipt) close=\(top.close != nil) visible=\(top.label?.window != nil) mounts=\(top.mounts) error=\(String(describing:m.lastError))"
        )
        return
    }
    // SwiftUI 交付系统 dismiss 的时间与主循环负载有关。只触发一次关闭，
    // 在审核预算内只读等待真正的审核请求，不通过重试掩盖丢失的回执。
    let options = RouteReviewOptions()
    m.setRouteInterceptors([review], options: options)
    close()
    let deadline = ProcessInfo.processInfo.systemUptime + options.checkTimeout
    while review.pending == nil && ProcessInfo.processInfo.systemUptime < deadline {
        await settle(20)
    }
    guard review.pending != nil else {
        log(
            "FAIL SwiftUI same path receipt calls=\(review.calls) mounts=\(top.mounts) visible=\(top.label?.window != nil) unchanged=\(m.navigationPathSnapshot.ids == after.ids)"
        )
        return
    }
    review.resolve(true)
    await m.waitUntilIdle()
    await settle(800)
    log(
        m.presentationID == root && review.calls == 1
            ? "PASS SwiftUI same path dismiss" : "FAIL SwiftUI same path target"
    )
}

// 自定义宿主直接确认自己的物理回执，不绑定系统适配器。
@MainActor
private func makeCustom(_ review: Review) async -> ModoraManager {
    var config = ModoraConfiguration()
    config.navigation.retention = .retained(maximumDepth: 4)
    let m = ModoraManager(types: [Screens.self], configuration: config)
    m.setRouteInterceptors([review])
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    return m
}
