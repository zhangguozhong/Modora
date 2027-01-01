import ModoraCore
import UIKit
import SwiftUI
import ModoraRouter
import ModoraPresentation

@MainActor
func makeManager(_ session: NavigationSession) async -> ModoraManager {
    var config = ModoraConfiguration()
    config.navigation.retention = .retained(maximumDepth: 8)
    let m = ModoraManager(types: [Pages.self], configuration: config, navigator: session)
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    return m
}
@MainActor
func atomic(_ w: UIWindow) async throws {
    // 最后一轮宿主校验可以同步交付真实返回。新页面不能覆盖这张回执。
    do {
        let session = NavigationSession()
        let manager = await makeManager(session)
        guard let key = session.bind(manager, render: { _ in }) else { throw CancellationError() }
        session.sync()
        let root = try await manager.openAndWait(Visit())
        _ = try await manager.openAndWait(Visit())
        var returned = false
        session.validateHost = {
            if !returned {
                returned = manager.navigationPathSnapshot.confirmReturn(to: root, in: manager)
            }
            return true
        }
        let candidate = try? await manager.openAndWait(Visit())
        await manager.waitUntilIdle()
        log(
            "returned=\(returned) candidate=\(candidate != nil) root=\(manager.presentationID == root)"
        )
        check(
            returned && candidate == nil && manager.presentationID == root,
            "physical return during final check"
        )
        session.close(key)
        await manager.waitUntilIdle()
    }
    // 模拟不能被计时任务抢占的同步宿主代码。
    func blockHost() { Thread.sleep(forTimeInterval: 0.25) }
    for mode in [
        "close", "reset", "pause", "postReset", "reject", "timeout", "blocked", "cancel", "good"
    ] {
        let s = NavigationSession(transitionLimit: 0.18)
        let m = await makeManager(s)
        guard let key = s.bind(m, render: { _ in }) else { throw CancellationError() }
        s.sync()
        let prior = try await m.openAndWait(Visit())
        var outcomes = [Bool](), drops = 0
        s.prepareHost = { page in
            if mode == "blocked" { blockHost() }
            if mode == "timeout" { try? await Task.sleep(nanoseconds: 450_000_000) }
            if mode == "cancel" { throw CancellationError() }
            return { ok in
                outcomes.append(ok)
                if ok && mode == "postReset" { m.resetSession() }
            }
        }
        var once = false
        s.validateHost = {
            if !once {
                once = true
                if mode == "pause" { s.pause(key) }
                if mode == "close" { s.close(key) }
                if mode == "reset" { m.resetSession() }
            }
            return mode != "reject"
        }
        let result = try? await m.openAndWait(Visit(release: { drops += 1 }))
        await m.waitUntilIdle()
        await settle(80)
        log("atomic \(mode) ok=\(result != nil) finish=\(outcomes) drops=\(drops)")
        if mode == "postReset" {
            check(result != nil && outcomes == [true] && drops == 1, "reset after terminal success")
        } else if mode == "good" {
            check(result != nil && outcomes == [true] && drops == 0, "commit once")
        } else {
            check(
                result == nil && outcomes == (mode == "cancel" ? [] : [false]) && drops == 1,
                "rollback " + mode
            )
            if mode != "close" && mode != "reset" {
                check(m.presentationID == prior, "prior " + mode)
            }
        }
        s.close(key)
        await m.waitUntilIdle()
        check(Counts.live == 0, "end " + mode)
    }
}
enum Node: Hashable {
    case root
    case visit(UUID)
    case foreign
}
@MainActor
final class Store {
    var items: [Node] = [.root]
    var mode = "ok"
    var during: (() -> Void)?
    func put(_ value: [Node]) {
        if mode == "drop" { return }
        if mode == "cover" {
            items.append(.foreign)
            return
        }
        items = mode == "rewrite" ? [.root, .foreign] : value
        let f = during
        during = nil
        f?()
    }
}
@MainActor
func ui() async throws -> (ModoraManager, SwiftUINavigationAdapter<Node>, Store) {
    let store = Store()
    let a = SwiftUINavigationAdapter<Node>(
        read: { store.items },
        write: { store.put($0) },
        embed: Node.visit,
        extract: {
            if case let .visit(id) = $0 { return id }
            return nil
        }
    )
    let m = await makeManager(a.session)
    guard a.attach(m) else { throw CancellationError() }
    return (m, a, store)
}
@MainActor
func paths(_ w: UIWindow) async throws {
    for mode in ["drop", "rewrite", "ok"] {
        let (m, a, store) = try await ui()
        let first = try await m.openAndWait(Visit())
        let old = a.binding
        var released = 0
        let second = try await m.openAndWait(Visit(release: { released += 1 }))
        old.wrappedValue = [.root]
        await m.waitUntilIdle()
        check(m.presentationID == second && store.items.count == 3, "stale binding " + mode)
        let b = a.binding
        store.mode = mode
        b.wrappedValue = [.root, .visit(first)]
        await m.waitUntilIdle()
        log(
            "path \(mode) count=\(store.items.count) prior=\(m.presentationID==second) released=\(released)"
        )
        if mode == "ok" {
            b.wrappedValue = [.root]
            await m.waitUntilIdle()
            check(m.presentationID == first && released == 1, "pop once")
        } else if mode == "drop" {
            check(m.presentationID == second && released == 0, "swallowed pop retains")
        } else {
            check(
                m.presentationID != first && m.currentRouter?.task({}) == nil,
                "rewrite no false return"
            )
        }
        store.mode = "ok"
        a.close()
        await m.waitUntilIdle()
    }
    for mode in ["drop", "rewrite"] {
        let (m, a, store) = try await ui()
        let id = try await m.openAndWait(Visit())
        store.mode = mode
        var drops = 0
        let result = try? await m.openAndWait(Visit(release: { drops += 1 }))
        await m.waitUntilIdle()
        check(
            result == nil && drops == 1 && (mode != "drop" || m.presentationID == id),
            "failed forward " + mode
        )
        store.mode = "ok"
        a.close()
        await m.waitUntilIdle()
    }
}
@MainActor
func permissions(_ w: UIWindow) async throws {
    let (m, a, store) = try await ui()
    var hits = 0
    _ = m.open(Notice(), callbacks: { hits += 1 })
    await m.waitUntilIdle()
    guard let r = m.currentRouter else { throw CancellationError() }
    store.items.append(.foreign)
    check(
        !r.emit(Notice.self) && r.task({}) == nil && hits == 0 && Counts.live == 1,
        "covered before notification"
    )
    a.observedChange()
    check(!r.emit(Notice.self) && Counts.live == 1, "covered retains scope")
    store.items.removeLast()
    a.observedChange()
    check(r.emit(Notice.self) && hits == 1, "foreground restores")
    store.items = [.root]
    check(!r.emit(Notice.self) && Counts.live == 1, "missing before event")
    a.observedChange()
    a.observedChange()
    await m.waitUntilIdle()
    check(Counts.live == 0 && !r.emit(Notice.self), "exit once")
    a.close()
}
@MainActor
func tabs(_ w: UIWindow) async throws {
    SDK.toggle()
    defer { SDK.toggle() }
    let t = UITabBarController()
    let a = AppNav(rootViewController: UIViewController()),
        b = AppNav(rootViewController: UIViewController())
    t.viewControllers = [a, b]
    w.rootViewController = t
    await settle(220)
    let m = ModoraManager(types: [Pages.self])
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    a.modora = m
    b.modora = m
    guard m.attach(a, synchronization: .hostEvents) else { throw CancellationError() }
    m.navigationAttachment?.animate = false
    _ = try await m.openAndWait(Visit())
    let oldSession = m.navigationAttachment!.session, oldKey = m.navigationAttachment!.key!
    var releases = 0
    _ = try await m.openAndWait(Visit(release: { releases += 1 }))
    SDK.nav = a
    SDK.kind = "lateBack"
    _ = a.popViewController(animated: false)
    SDK.kind = ""
    t.selectedIndex = 1
    await settle(220)
    // 绑定到 A 的适配器不能在返回 false 前偷偷激活 B。
    let competitor = ModoraManager(types: [], navigator: oldSession)
    let bridge = UIKitNavigationAdapter(oldSession)
    check(
        !bridge.attach(b, to: competitor) && competitor.navigator === oldSession
            && competitor.navigationAttachment == nil && oldSession.manager === m
            && NavigationAttachment.owners.object(forKey: b) == nil,
        "rejected foreign session preserves injected navigator and leaves stack unclaimed"
    )
    let original = m.navigationAttachment
    let visit = m.presentationID
    let forbidden = SceneOrigin.$reviewing.withValue(true) { m.attach(b) }
    check(
        !forbidden && m.navigationAttachment === original && m.presentationID == visit,
        "review cannot switch stack or change strategy"
    )
    check(
        !bridge.attach(b, to: m) && m.navigationAttachment === original && m.presentationID == visit
            && m.navigator === oldSession,
        "failed attach preserves host and visit"
    )
    guard m.attach(b, synchronization: .hostEvents) else { throw CancellationError() }
    m.navigationAttachment?.animate = false
    var hits = 0
    _ = m.open(Notice(), callbacks: { hits += 1 })
    await m.waitUntilIdle()
    let bid = m.presentationID, router = m.currentRouter!
    await settle(630)
    log(
        "A=\(a.viewControllers.count) B=\(b.viewControllers.count) live=\(Counts.live) drops=\(releases)"
    )
    check(m.presentationID == bid && router.emit(Notice.self) && hits == 1, "B isolated")
    check(
        releases == 1 && Counts.live == 2 && a.viewControllers.count == 2,
        "hidden A pop preserves prefix"
    )
    t.selectedIndex = 0
    await settle(220)
    check(
        m.attach(a) && m.navigationAttachment?.boundary.synchronization == .automatic,
        "restored stack switches to automatic"
    )
    check(
        m.attach(a, synchronization: .hostEvents)
            && m.navigationAttachment?.boundary.synchronization == .hostEvents,
        "same stack switches to host events"
    )
    t.selectedIndex = 1
    await settle(220)
    check(
        m.attach(b) && m.navigationAttachment?.boundary.synchronization == .automatic
            && m.presentationID == bid,
        "restored B keeps visit and updates strategy"
    )
    oldSession.close(oldKey)
    oldSession.close(oldKey)
    await m.waitUntilIdle()
    check(
        m.presentationID == bid && router.emit(Notice.self) && hits == 2 && Counts.live == 1,
        "hidden close only evicts A"
    )
    await m.detach()
    check(Counts.live == 0, "tabs cleaned")
}
@MainActor
func readback(_ w: UIWindow) async throws {
    for mode in ["sync", "cover", "retry", "aba", "reenter", "close", "reset", "delay", "protected"]
    {
        let (m, a, store) = try await ui()
        var drops = 0
        let id = try await m.openAndWait(
            Visit(
                navigationPolicy: mode == "protected" ? .requiresReview : .standard,
                release: { drops += 1 }
            )
        )
        let b = a.binding
        let prior = store.items
        switch mode {
        case "sync", "cover", "retry":
            if mode == "sync" { store.during = { a.session.sync() } }
            let second = try await m.openAndWait(Visit())
            let current = a.binding
            if mode == "sync" { store.during = { a.session.sync() } }
            if mode == "cover" { store.mode = "cover" }
            if mode == "retry" { store.mode = "drop" }
            current.wrappedValue = prior
            await m.waitUntilIdle()
            store.mode = "ok"
            if mode == "cover" {
                check(
                    m.presentationID == second && m.currentRouter?.task({}) == nil
                        && Counts.live == 2,
                    "rewrite cover retains"
                )
                _ = store.items.popLast()
                a.observedChange()
                check(m.currentRouter?.task({}) != nil, "rewrite cover restored")
            } else {
                if mode == "retry" {
                    current.wrappedValue = prior
                    await m.waitUntilIdle()
                }
                check(m.presentationID == id && Counts.live == 1, "return " + mode)
            }
        case "aba":
            b.wrappedValue = prior + [.foreign]
            a.binding.wrappedValue = prior
            b.wrappedValue = [.root]
            await m.waitUntilIdle()
            check(store.items == prior && m.presentationID == id && drops == 0, "ABA stale Binding")
        case "reenter":
            store.during = {
                b.wrappedValue = [.root]
                a.observedChange()
            }
            b.wrappedValue = prior + [.foreign]
            check(
                m.presentationID == id && store.items == prior + [.foreign] && drops == 0,
                "reentrant write ignored"
            )
        case "close", "reset":
            store.during = { if mode == "close" { a.close() } else { m.resetSession() } }
            let result = try? await m.openAndWait(Visit(release: { drops += 1 }))
            await m.waitUntilIdle()
            check(result == nil && drops == 2 && m.presentationID == nil, "setter " + mode)
            check(store.items == [.root], "no orphan path " + mode)
        case "delay":
            store.mode = "drop"
            b.wrappedValue = [.root]
            await m.waitUntilIdle()
            check(m.presentationID == id && drops == 0, "no premature exit")
            store.mode = "ok"
            store.items = [.root]
            a.observedChange()
            a.observedChange()
            await m.waitUntilIdle()
            check(drops == 1 && m.presentationID == nil, "late observed exit once")
        default:
            b.wrappedValue = [.root]
            await m.waitUntilIdle()
            check(
                store.items == prior && m.presentationID == id && drops == 0,
                "controlled path retained"
            )
        }
        a.close()
        await m.waitUntilIdle()
        check(Counts.live == 0, "readback cleaned " + mode)
    }
}
@MainActor
func results(_ w: UIWindow) async throws {
    let (m, a, store) = try await ui()
    var ended = 0
    let baseline = m.diagnosticSnapshot()
    let t = Task { @MainActor in
        defer { ended += 1 }
        return try? await m.openForResult(Choice())
    }
    // 等待真正发布页面，不能以主线程恰好在固定毫秒数内完成作为成功条件。
    try await awaitState { m.currentRouter != nil && Counts.live == 1 }
    guard let r = m.currentRouter else {
        t.cancel()
        throw CancellationError()
    }
    store.items.append(.foreign)
    check(
        !r.finish(Choice.self, returning: 1) && ended == 0 && Counts.live == 1,
        "covered result rejected"
    )
    store.items.removeLast()
    m.transition(to: .background)
    await m.waitUntilIdle()
    check(
        !r.finish(Choice.self, returning: 2) && r.task({}) == nil && ended == 0,
        "background no grants"
    )
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    check(
        r.finish(Choice.self, returning: 3) && !r.finish(Choice.self, returning: 4),
        "result once"
    )
    try await awaitState { ended == 1 }
    t.cancel()
    let result = await t.value
    check(result == 3 && ended == 1, "single result delivery")
    a.close()
    a.close()
    m.disconnect()
    await m.waitUntilIdle()
    check(Counts.live == 0 && r.task({}) == nil, "disconnect release")
    // 对比本窗口原有资源。其他窗口和应用作用域中的对象可以继续存活。
    let final = m.diagnosticSnapshot()
    check(
        final.pendingResultCount == baseline.pendingResultCount
            && final.pageTaskCount == baseline.pageTaskCount
            && final.retainedPageCount == baseline.retainedPageCount
            && final.subscriptionCount == baseline.subscriptionCount
            && final.pendingCommands == baseline.pendingCommands,
        "result disconnect restores window resource baseline"
    )
}
@MainActor
func native(_ w: UIWindow) async throws {
    for mode in ["cancel", "switch", "release"] {
        let n = AppNav(rootViewController: UIViewController())
        w.rootViewController = n
        await settle(160)
        let m = ModoraManager(types: [Pages.self])
        n.modora = m
        m.connect(SceneContext())
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        guard m.attach(n, synchronization: .hostEvents), let l = m.navigationAttachment else {
            throw CancellationError()
        }

        l.animate = false
        let id = try await m.openAndWait(Visit())
        var drops = 0
        let prior = n.topViewController
        let foreign = UIViewController()
        if mode == "release" {
            n.afterPush = { [weak l] in l?.close() }
        } else {
            n.afterPush = { [weak l, weak n] in
                if mode == "switch", let n {
                    n.setViewControllers(n.viewControllers + [foreign], animated: false)
                }
                l?.session.validateHost = { false }
            }
        }
        let failed = try? await m.openAndWait(Visit(release: { drops += 1 }))
        await m.waitUntilIdle()
        await settle(120)
        if mode == "release" {
            check(
                failed == nil && drops == 1 && Counts.live == 0 && n.viewControllers.count == 1,
                "close while staging"
            )
        } else {
            check(
                failed == nil && drops == 1 && m.presentationID == id && Counts.live == 1,
                "UIKit rollback " + mode
            )
            check(
                n.topViewController === (mode == "switch" ? foreign : prior)
                    && n.viewControllers.count == (mode == "switch" ? 3 : 2),
                "UIKit preserves host " + mode
            )
        }
        await m.detach()
        check(Counts.live == 0, "UIKit teardown " + mode)
    }
}

/// 在真正交换 UIKit 方法的测试进程里模拟吞写、重定向和延迟写入。
/// 外部控制器不属于受管访问。失败清理不能删除它，也不能把迟到候选登记为成功。
@MainActor
func hooks(_ window: UIWindow) async throws {
    SDK.toggle()
    defer {
        SDK.kind = ""
        SDK.nav = nil
        SDK.toggle()
    }
    for kind in ["drop", "redirect", "delay", "ignoreBack"] {
        let host = UIViewController(), nav = AppNav(rootViewController: host)
        window.rootViewController = nav
        let delegate = HostDelegate()
        nav.delegate = delegate
        await settle(200)
        let session = NavigationSession(transitionLimit: 0.25)
        let manager = await makeManager(session)
        nav.modora = manager
        guard manager.attach(nav) else { throw CancellationError() }
        manager.navigationAttachment?.animate = false
        let original = try await manager.openAndWait(Visit())
        var drops = 0
        SDK.nav = nav
        SDK.kind = kind
        if kind == "ignoreBack" {
            _ = nav.popViewController(animated: false)
            await settle(100)
            check(
                manager.presentationID == original && nav.viewControllers.count == 2,
                "ignored pop retains visit"
            )
        } else {
            let token = try? await manager.openAndWait(Visit(release: { drops += 1 }))
            SDK.kind = ""
            await settle(650)
            manager.navigation.didChangeStack(in: nav)
            await settle(120)
            check(
                token == nil && manager.presentationID == original && drops == 1,
                "hook rollback " + kind
            )
            check(
                nav.viewControllers.count == (kind == "redirect" ? 3 : 2)
                    && nav.delegate === delegate,
                "preserve host " + kind
            )
        }
        SDK.kind = ""
        await manager.detach()
        check(
            Counts.live == 0 && nav.delegate === delegate && nav.viewControllers.first === host,
            "hook cleanup " + kind
        )
    }
}

/// 宿主临时暂停时不销毁受管实例。绕过校验直接删掉受保护区段属于外部强退，
/// 旧访问只能被撤销一次，重复的宿主信号不应多发诊断或重复释放。
@MainActor
func hostLifecycle(_ window: UIWindow) async throws {
    let root = UIViewController()
    let nav = UINavigationController(rootViewController: root)
    window.rootViewController = nav
    await settle(250)
    let prefix = UIViewController()
    nav.pushViewController(prefix, animated: false)
    await settle(80)
    let enabled = nav.interactivePopGestureRecognizer?.isEnabled
    let adapter = UIKitNavigationAdapter()
    let manager = await makeManager(adapter.session)
    guard adapter.attach(nav, to: manager) else { throw CancellationError() }
    manager.navigationAttachment?.animate = false
    var exits = 0
    manager.onDiagnosticEvent = { event in
        if event.isExternalNavigationExit && event.cancellationReason == .sourceRevoked {
            exits += 1
        }
    }
    // 会话重置仍然保留导航绑定，不能依赖解绑时的 cleanup 恢复宿主手势。
    _ = try await manager.openAndWait(Visit(navigationPolicy: .protected))
    check(
        nav.interactivePopGestureRecognizer?.isEnabled == false,
        "protected segment disables gesture"
    )
    manager.resetSession()
    await manager.waitUntilIdle()
    try await awaitState { nav.topViewController === prefix && Counts.live == 0 }
    check(
        nav.topViewController === prefix
            && nav.interactivePopGestureRecognizer?.isEnabled == enabled
            && manager.navigationAttachment != nil && Counts.live == 0,
        "bound reset restores gesture and releases protected segment"
    )
    let id = try await manager.openAndWait(Visit(navigationPolicy: .protected))
    let view = nav.topViewController
    adapter.pause()
    check(
        manager.currentRouter?.task({}) == nil && Counts.live == 1,
        "paused stack has no authority"
    )
    check(
        adapter.attach(nav, to: manager) && manager.presentationID == id
            && nav.topViewController === view && manager.permitsHostAction,
        "resume original instance"
    )
    nav.setViewControllers([root, prefix], animated: false)
    manager.navigation.didChangeStack(in: nav)
    manager.navigation.didChangeStack(in: nav)
    for _ in 0..<100 where exits == 0 { await settle(10) }
    await manager.waitUntilIdle()
    check(
        exits == 1 && manager.currentPage == nil && Counts.live == 0,
        "forced exit one diagnostic and release"
    )
    check(
        enabled == true && nav.interactivePopGestureRecognizer?.isEnabled == enabled,
        "host gesture restored on segment exit"
    )
    await manager.detach()

    // 强制退出本身已撤销旧绑定。用独立的活动绑定验证重连，避免空绑定误通过。
    let next = await makeManager(NavigationSession())
    guard next.attach(nav), let attachment = next.navigationAttachment,
        let scene = next.requestedSceneContext, attachment.hasHost
    else { throw CancellationError() }
    next.attachScene(SceneContext(id: scene.id))
    check(!attachment.hasHost, "same identifier new connection invalidates previous attachment")
    await next.waitUntilIdle()
    await next.detach()
}
