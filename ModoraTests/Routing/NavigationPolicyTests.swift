import XCTest
import Foundation
import ModoraModule
import ModoraRouter
import ModoraService
private struct Page: CallbackRoute, NavigationPolicyProviding {
    typealias Callbacks = (Int) -> Void
    var index: Int
    var navigationPolicy: NavigationPolicy
    init(_ i: Int, _ preview: Bool = false, _ first: Bool = false) {
        index = i
        navigationPolicy = NavigationPolicy(
            contentProtection: preview ? .standard : .protected,
            backBehavior: first ? .reviewFirst : .automatic
        )
    }
}
private struct Safe: ModuleRoute { var bad = false }
private struct Pick: ResultRoute { typealias Result = Int }
@RouteProvider
private enum Screens {
    @Route
    static func visit(_ p: Page, context: RouteContext) throws -> Int {
        Counts.created += 1
        try context.onRelease { Counts.released += 1 }
        return p.index
    }
    @Route
    static func merged(_ p: Merged) -> Int { 100 }
    @Route
    static func pick(_ p: Pick) -> Int { 77 }
    @Route
    static func safe(_ s: Safe, router: ModuleRouter) -> Int {
        if s.bad { router.open(Page(404)) }
        return 0
    }
}
@MainActor
private enum Counts { static var created = 0, released = 0 }
@MainActor
private final class Gate: RouteInterceptor {
    var back: CheckedContinuation<RouteDecision, Never>?
    var rescue: CheckedContinuation<RouteDecision, Never>?
    var earlier: CheckedContinuation<RouteDecision, Never>?
    var rescues = 0
    var backDelay = false
    var mode = "allow"
    var targets = [Int]()
    func intercept(_ c: RouteInterceptionContext) async throws -> RouteDecision {
        if case .back = c.intent {
            targets.append((c.route as? Page)?.index ?? -1)
            if backDelay { return await withCheckedContinuation { back = $0 } }
            return .reject
        }
        if c.route is Merged { return await withCheckedContinuation { earlier = $0 } }
        if c.route is Safe {
            rescues += 1
            switch mode {
            case "deny": return .reject
            case "redirect": return .redirect(Page(500))
            case "login": return .suspend(RouteRequirement("auth"))
            case "hold", "timeout": return await withCheckedContinuation { rescue = $0 }
            default: break
            }
        }
        return .allow
    }
}
@MainActor
private func waitForGate(_ p: () -> Bool) async {
    for _ in 0..<30000 {
        if p() { return }
        await Task.yield()
    }
    XCTAssertTrue(p(), "gate timeout")
}
@MainActor
private func make(_ retained: Bool = true) -> ModoraManager {
    var c = ModoraConfiguration()
    if retained { c.navigation.retention = .retained(maximumDepth: 8) }
    return ModoraManager(types: [Screens.self], configuration: c)
}
@MainActor
private enum Scenario {
    static func mixed(_ keep: Bool) async throws {
        let m = make(keep)
        let a = try await m.openAndWait(Page(1))
        let b = try await m.openAndWait(Page(2, true, true))
        let c = try await m.openAndWait(Page(3, true))
        let d = try await m.openAndWait(Page(4, true))
        XCTAssertTrue(
            !m.allowsNativeBack(to: a, protectingContent: true) && !m.allowsNativeBack
                && m.allowsNativeBack(to: c, protectingContent: false)
        )
        var seen = [UUID]()
        m.setBackHandler {
            seen.append($0.sourceID)
            return $0.sourceID != b
        }
        m.popTo(a)
        await m.waitUntilIdle()
        XCTAssertTrue(m.presentationID == d && seen == [d, c, b])
        m.setBackHandler(nil)
        m.popTo(a)
        await m.waitUntilIdle()
        XCTAssertTrue(m.currentPage as? Int == 1 && !m.canGoBack && (m.presentationID == a) == keep)
        let x = m.presentationID!
        _ = try await m.openAndWait(Page(5, true))
        XCTAssertTrue(
            !m.allowsNativeBack(to: x, protectingContent: false)
                && m.allowsNativeBack(to: x, protectingContent: true)
        )
        let old = m.navigationReceipt!
        if keep {
            m.confirmNavigationDismissal(old, returningTo: x)
        } else {
            m.presentationDidDismiss(old)
        }
        await m.waitUntilIdle()
        XCTAssertTrue(m.currentPage as? Int == 1)
        m.confirmNavigationDismissal(old)
        await m.waitUntilIdle()
        XCTAssertTrue(m.currentPage as? Int == 1)
        _ = try await m.openAndWait(Page(6, true, true))
        m.setNavigationFallback { _ in Safe() }
        m.confirmNavigationDismissal(m.navigationReceipt!)
        await m.waitUntilIdle()
        XCTAssertTrue(m.currentPage as? Int == 0 && !m.canGoBack)
        m.resetSession()
        await m.waitUntilIdle()
    }
    static func recover(_ mode: String, _ keep: Bool) async throws {
        let m = make(keep), g = Gate()
        m.connect(SceneContext())
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        let root = try await m.openAndWait(Page(1))
        _ = try await m.openAndWait(Page(2))
        g.mode =
            ["user", "reset", "disconnect", "timeout"].contains(mode)
            ? (mode == "timeout" ? "timeout" : "hold") : mode
        var options = RouteReviewOptions()
        options.checkTimeout = mode == "timeout" ? 0.08 : 3
        m.setRouteInterceptors([g], options: options)
        var tries = 0
        m.setNavigationFallback { _ in
            tries += 1
            return Safe(bad: mode == "builder")
        }
        let stamp = m.navigationReceipt!
        m.confirmNavigationDismissal(stamp, returningTo: root)
        if ["hold", "timeout"].contains(g.mode) {
            await waitForGate { g.rescue != nil }
            XCTAssertTrue(m.currentPage == nil && !m.canGoBack)
            if mode == "user" { m.open(Page(3)) }
            if mode == "reset" { m.resetSession() }
            if mode == "disconnect" { m.disconnect() }
            if mode == "timeout" { try await Task.sleep(nanoseconds: 150_000_000) }
            g.rescue?.resume(returning: .allow)
            g.rescue = nil
        }
        await m.waitUntilIdle()
        m.confirmNavigationDismissal(stamp)
        await m.waitUntilIdle()
        let expected: Int? = mode == "user" ? 3 : mode == "allow" ? 0 : nil

        XCTAssertTrue(
            m.currentPage as? Int == expected && tries == 1 && g.rescues == 1 && g.targets == [1]
        )
        m.resetSession()
        await m.waitUntilIdle()
    }
    static func tasks(_ keep: Bool) async throws {
        let m = make(keep), other = make(keep)
        _ = try await m.openAndWait(Page(1))
        var events = [Int]()
        _ = try await m.open(Page(2)) { events.append($0) }.value()
        let router = m.currentRouter!, ticket = m.navigationReceipt!
        let gate = Gate()
        gate.backDelay = true
        m.setRouteInterceptors([gate])
        var started = false, ready = false, stale = false
        let job = router.task {
            started = true
            while !ready { await Task.yield() }
            stale = router.emit(Page.self, value: 42)
        }!
        await waitForGate { started }
        m.confirmNavigationDismissal(ticket)
        XCTAssertTrue(job.isCancelled)
        await waitForGate { gate.back != nil }
        XCTAssertTrue(!router.emit(Page.self, value: 33))
        _ = try await other.openAndWait(Page(7))
        gate.back?.resume(returning: .allow)
        gate.back = nil
        await m.waitUntilIdle()
        ready = true
        await job.value
        XCTAssertTrue(
            !stale && events.isEmpty && m.currentPage as? Int == 1 && other.currentPage as? Int == 7
        )
        m.setRouteInterceptors([])
        _ = try await m.open(Page(9)) { events.append($0) }.value()
        let saved = m.navigationReceipt!
        var late: Task<Bool, Never>?, release = false
        let parent = try XCTUnwrap(
            m.currentRouter?.task {
                late = Task { @MainActor in
                    while !release { await Task.yield() }
                    return m.currentRouter!.emit(Page.self, value: 12)
                }
            }
        )
        await parent.value
        _ = try await m.openAndWait(Page(10))
        m.goBack()
        await m.waitUntilIdle()
        release = true
        let delivered = await late!.value
        XCTAssertNotEqual(m.navigationReceipt, saved)
        XCTAssertTrue(!delivered && events.isEmpty)
        if keep { XCTAssertTrue(m.currentRouter!.emit(Page.self, value: 1) && events == [1]) }
        m.resetSession()
        other.resetSession()
        await m.waitUntilIdle()
        await other.waitUntilIdle()
    }
}

@MainActor
final class NavigationPolicyTests: XCTestCase {
    /// 即使没有让出主线程，重置前的任务也不能在重置之后继续修改窗口状态。
    func testResetRevokesImmediately() async throws {
        let m = make()
        _ = try await m.openAndWait(Page(1))
        let task = try XCTUnwrap(
            m.currentRouter?.task {
                m.resetSession()
                XCTAssertNil(m.navigationReceipt)
                m.setPaused(true)
                m.setBackHandler { _ in false }
            }
        )
        await task.value
        await m.waitUntilIdle()
        XCTAssertFalse(m.isPaused)
        _ = try await m.openAndWait(Page(2))
        _ = try await m.openAndWait(Page(3))
        XCTAssertTrue(m.allowsNativeBack)
    }

    /// 保留模式恢复 B 时路径仍为 A、B，但第一次展示 B 的回执不能再次生效。
    func testSamePathNewActivation() async throws {
        let m = make()
        let root = try await m.openAndWait(Page(1))
        _ = try await m.openAndWait(Page(2))
        let old = m.navigationPathSnapshot
        _ = try await m.openAndWait(Page(3))
        XCTAssertFalse(old.confirmReturn(to: root, in: m))
        m.goBack()
        await m.waitUntilIdle()
        let restored = m.navigationPathSnapshot
        XCTAssertEqual(restored.ids, old.ids)
        XCTAssertNotEqual(restored.receipt, old.receipt)
        XCTAssertFalse(old.confirmReturn(to: root, in: m))
        XCTAssertTrue(restored.confirmReturn(to: root, in: m))
        await m.waitUntilIdle()
        XCTAssertEqual(m.presentationID, root)
    }

    /// 真实物理边界之前的审核、合并池及同轮点击均不得穿透回退锁。
    func testDismissalCancelsOlderReviewAndRejectsCoalescing() async throws {
        for retained in [false, true] { try await Scenario.race(retained) }
    }
    /// 不复用旧 ResultRoute 的完成权限，普通 Task 继承回调激活凭据。
    func testCallbackAndResultActivation() async throws {
        for retained in [false, true] { try await Scenario.inherited(retained) }
    }
    func testIntermediateGuardAndExactTarget() async throws {
        for retained in [false, true] { try await Scenario.mixed(retained) }
    }
    func testSingleFallbackAndCompetingIntents() async throws {
        for retained in [false, true] {
            for mode in [
                "allow", "deny", "redirect", "login", "builder", "user", "reset", "disconnect",
                "timeout"
            ] {
                try await Scenario.recover(mode, retained)
            }
        }
    }
    func testPageTasksAcrossWindowsAndBothRetentionModes() async throws {
        let before = Counts.created - Counts.released
        for retained in [false, true] {
            for _ in 0..<25 { try await Scenario.tasks(retained) }
        }
        XCTAssertEqual(Counts.created - Counts.released, before)
    }
}

private struct Merged: CoalescingRoute { var coalescingKey: AnyHashable { 0 } }
private extension Scenario {
    static func race(_ keep: Bool) async throws {
        let m = make(keep), g = Gate()
        m.connect(SceneContext())
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        var fallback = 0
        m.setNavigationFallback { _ in
            fallback += 1
            return Safe()
        }
        _ = try await m.openAndWait(Page(1))
        let r = m.navigationReceipt!
        m.confirmNavigationDismissal(r)
        let pending = m.submit(Page(100))
        do {
            _ = try await pending.value()
            XCTAssertTrue(false)
        } catch RequestFailure.unavailable {}
        await m.waitUntilIdle()
        XCTAssertTrue(fallback == 0 && m.currentPage == nil)
        let a = try await m.openAndWait(Page(2))
        _ = try await m.openAndWait(Page(3))
        g.backDelay = true
        m.setRouteInterceptors([g])
        let old = m.submit(Merged())
        await waitForGate { g.earlier != nil }
        m.confirmNavigationDismissal(m.navigationReceipt!, returningTo: a)
        let second = m.submit(Merged())
        do {
            _ = try await second.value()
            XCTAssertTrue(false)
        } catch RequestFailure.unavailable {}
        await waitForGate { g.back != nil }
        g.back?.resume(returning: .reject)
        g.back = nil
        await waitForGate { m.currentPage as? Int == 0 }
        g.earlier?.resume(returning: .allow)
        g.earlier = nil
        do {
            _ = try await old.value()
            XCTAssertTrue(false)
        } catch {}
        await m.waitUntilIdle()
        XCTAssertTrue(m.currentPage as? Int == 0 && fallback == 1)
        m.setRouteInterceptors([])
        var armed = false
        _ = try await m.openAndWait(Page(4))
        let job = m.currentRouter!.task {
            await withTaskCancellationHandler(
                operation: {
                    armed = true
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                },
                onCancel: { MainActor.assumeIsolated { m.resetSession() } }
            )
        }!
        await waitForGate { armed }
        m.confirmNavigationDismissal(m.navigationReceipt!)
        await job.value
        await m.waitUntilIdle()
        XCTAssertTrue(m.currentPage == nil && fallback == 1 && m.pendingNative == nil)
        m.resetSession()
        await m.waitUntilIdle()
    }
    static func inherited(_ keep: Bool) async throws {
        let m = make(keep)
        var child: Task<Bool, Never>?, ready = false, events = [Int]()
        _ = try await m.open(Page(8)) { i in
            child = Task { @MainActor in
                while !ready { await Task.yield() }
                return m.currentRouter!.emit(Page.self, value: i + 1)
            }
        }.value()
        XCTAssertTrue(m.currentRouter!.emit(Page.self, value: 8))
        _ = try await m.open(Page(9)) { events.append($0) }.value()
        ready = true
        let sent = await child!.value
        XCTAssertTrue(!sent && events.isEmpty)
        if keep {
            let result = Task { try await m.openForResult(Pick()) }
            await waitForGate { m.currentPage as? Int == 77 }
            var start = false, late = false
            let saved = m.currentRouter!
            let stale = saved.task {
                while !start { await Task.yield() }
                late = saved.finish(Pick.self, returning: 99)
            }!
            await Task.yield()
            _ = try await m.openAndWait(Page(5))
            m.goBack()
            await m.waitUntilIdle()
            start = true
            await stale.value
            XCTAssertTrue(!late && m.currentRouter!.finish(Pick.self, returning: 1))
            let n = try await result.value
            XCTAssertTrue(n == 1)
        }
        m.resetSession()
        await m.waitUntilIdle()
    }
}

/// 首页没有路由参数时，策略仍须按访问生效，不能要求应用为了离开检查新增一条路由。
@SubApp
private final class PolicyHome: SubApplication {
    func home(_ router: ModuleRouter) -> Int { 1 }
}
@SubApp
private final class OtherHome: SubApplication {
    func home(_ router: ModuleRouter) -> Int { 2 }
}
extension NavigationPolicyTests {
    func testModuleHomeWithoutRouteOrInterceptor() async throws {
        let m = ModoraManager(types: [PolicyHome.self, OtherHome.self])
        let first = try XCTUnwrap(m.descriptor(for: PolicyHome.self))
        let second = try XCTUnwrap(m.descriptor(for: OtherHome.self))
        m.navigationPolicyForModule = { _ in .protected }
        m.open(first)
        await m.waitUntilIdle()
        XCTAssertEqual(m.currentPage as? Int, 1)
        m.open(second)
        await m.waitUntilIdle()
        XCTAssertEqual(m.currentPage as? Int, 2)
        XCTAssertFalse(m.allowsNativeBack)
        var calls = 0
        m.setBackHandler { context in
            calls += 1
            XCTAssertNil(context.route)
            return false
        }
        m.goBack()
        await m.waitUntilIdle()
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(m.currentPage as? Int, 2)
        m.setBackHandler(nil)
        m.goBack()
        await m.waitUntilIdle()
        XCTAssertEqual(m.currentPage as? Int, 1)
    }
}
