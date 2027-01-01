import Foundation
import XCTest
import ModoraTesting
import ModoraDeepLink
import ModoraModule
import ModoraRouter
import ModoraService
@Service(scope: .page)
private final class Local {}
private final class Page {
    let local: Local
    init(_ local: Local) { self.local = local }
}
private struct Edit: CallbackRoute {
    var id = 0
    var backend = false
    typealias Callbacks = (String) -> Void
}
private struct Pick: ResultRoute { typealias Result = Int }
private struct Fail: ModuleRoute {}
@RouteProvider
private enum Screens {
    @Route
    static func edit(_ route: Edit, context: RouteContext) throws -> Page {
        if route.backend { Fixture.api = try context.resolve(API.self) }
        return try Fixture.page(context)
    }
    @Route
    static func pick(_ route: Pick, context: RouteContext) throws -> Page {
        try Fixture.page(context)
    }
    @Route
    static func fail(_ route: Fail, context: RouteContext) throws -> Page {
        let p = try Fixture.page(context)
        Fixture.failed = p.local
        throw CancellationError()
    }
}
@MainActor
private enum Fixture {
    static weak var api: (any API)?
    static var releases = 0
    static weak var failed: Local?
    static func page(_ c: RouteContext) throws -> Page {
        try c.onRelease { releases += 1 }
        return try Page(c.resolve(Local.self))
    }
    static func make(_ depth: Int = 4) async -> ModoraManager {
        var options = ModoraConfiguration()
        options.navigation.retention = .retained(maximumDepth: depth)
        let m = ModoraManager(
            types: [Screens.self, Local.self, Backend.self],
            configuration: options
        )
        m.connect(SceneContext())
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        return m
    }
    static func pick(_ m: ModoraManager) async -> Task<Int, Error> {
        let old = m.presentationID
        let t = Task { try await m.openForResult(Pick()) }
        for _ in 0..<1000 {
            await Task.yield()
            await m.waitUntilIdle()
            if m.presentationID != old { return t }
        }
        fatalError("pick not ready")
    }
}
@MainActor
private protocol API: AnyObject {}
@BizModule
private final class Backend: BizModule, API {
    static var provides: [Any.Type] { [API.self] }
}
@MainActor
private final class Gate: RouteInterceptor {
    let login = RouteRequirement("auth")
    var approved = false, reject = false, targets = [Int]()
    var held: CheckedContinuation<Bool, Never>?
    func intercept(_ ctx: RouteInterceptionContext) async throws -> RouteDecision {
        guard case .back = ctx.intent else { return .allow }
        targets.append((ctx.route as? Edit)?.id ?? -1)
        return reject ? .reject : approved ? .allow : .suspend(login)
    }
    func install(_ m: ModoraManager) {
        var options = RouteReviewOptions()
        options.coordinate(login) { [self] in await withCheckedContinuation { held = $0 } }
        m.setRouteInterceptors([self], options: options)
    }
    func wait() async {
        for _ in 0..<10000 where held == nil { await Task.yield() }
        precondition(held != nil)
    }
    func resolve() {
        approved = true
        let c = held
        held = nil
        c?.resume(returning: true)
    }
}
private extension ModoraManager {
    var number: Int { (presentation?.route as? Edit)?.id ?? -1 }
}
@MainActor
private final class Model {
    @LazyInjected(Local.self)
    var service
}
private struct LazyPage: ModuleRoute {}
@RouteProvider
private enum LazyScreens {
    @Route
    static func lazy(_ r: LazyPage) -> Model { Model() }
    @Route
    static func another(_ r: Edit) -> Int { r.id }
}

@MainActor
final class RetainedNavigationTests: XCTestCase {
    func testNestedResultsRollbackAndReclamation() async throws {
        Fixture.releases = 0

        let a = await Fixture.make(), b = await Fixture.make()
        var events = [String]()
        _ = try await b.open(Edit()) { events.append("b" + $0) }.value()
        let br = b.currentRouter!
        _ = try await a.openAndWait(Edit())
        let h = a.open(Edit()) { events.append($0) }
        let id = try await h.value()
        let r = a.currentRouter!
        weak var original: Page?
        original = a.currentPage as? Page
        weak var service: Local?
        service = original?.local
        let c = await Fixture.pick(a)
        let cr = a.currentRouter!
        let d = await Fixture.pick(a)
        let dr = a.currentRouter!
        XCTAssertTrue(!r.emit(Edit.self, value: "hidden") && !cr.finish(Pick.self, returning: -1))
        XCTAssertTrue(dr.finish(Pick.self, returning: 4) && !dr.finish(Pick.self, returning: 5))
        let v = try await d.value
        XCTAssertTrue(v == 4)
        a.goBack()
        await a.waitUntilIdle()
        XCTAssertTrue(cr.finish(Pick.self, returning: 3))
        let w = try await c.value
        XCTAssertTrue(w == 3)
        a.goBack()
        await a.waitUntilIdle()
        XCTAssertTrue(
            a.presentationID == id && original != nil && original === a.currentPage as? Page
                && service != nil
        )
        XCTAssertTrue(
            r.emit(Edit.self, value: "saved") && events == ["saved"] && Fixture.releases == 2
        )

        let n = Fixture.releases
        do {
            _ = try await a.openAndWait(Fail())
            XCTFail()
        } catch {}
        XCTAssertTrue(
            Fixture.failed == nil && Fixture.releases == n + 1
                && original === a.currentPage as? Page && a.retainedEntries.count == 1
                && r.emit(Edit.self, value: "rollback")
        )

        let pending = await Fixture.pick(a)
        let group = a.modules.first { $0.id == a.activeModuleID }!
        a.unload(group)
        await a.waitUntilIdle()
        guard case .unloadRejected = a.lastError else {
            XCTFail("安全卸载应拒绝")
            return
        }
        a.unload(group, policy: .cascade)
        await a.waitUntilIdle()
        do {
            _ = try await pending.value
            XCTFail()
        } catch {}
        XCTAssertTrue(
            a.currentPage == nil && a.retainedEntries.isEmpty && original == nil && service == nil
                && !r.emit(Edit.self, value: "late")
        )
        XCTAssertTrue(br.emit(Edit.self, value: "ok") && events.last == "bok")

        let m = await Fixture.make(1)
        _ = try await m.openAndWait(Edit())
        _ = try await m.openAndWait(Edit())
        let before = m.presentationID
        do {
            _ = try await m.openAndWait(Edit())
            XCTFail()
        } catch {}
        XCTAssertTrue(m.presentationID == before && m.retainedEntries.count == 1)
        m.resetSession()
        await m.waitUntilIdle()
        XCTAssertTrue(m.retainedEntries.isEmpty)
        let start = Fixture.releases
        for i in 0..<200 {
            let q = m.open(Edit()) { _ in XCTFail() }
            _ = try await q.value()
            let prev = m.currentRouter!
            _ = try await m.openAndWait(Edit())
            q.cancel()
            m.goBack()
            await m.waitUntilIdle()
            XCTAssertTrue(!prev.emit(Edit.self, value: "cancel"))
            m.resetSession()
            await m.waitUntilIdle()
            XCTAssertTrue(Fixture.releases - start == (i + 1) * 2)
        }

        let t = await Fixture.pick(b)
        _ = try await b.openAndWait(Edit())
        b.disconnect()
        await b.waitUntilIdle()
        do {
            _ = try await t.value
            XCTFail()
        } catch {}
        XCTAssertTrue(b.retainedEntries.isEmpty && b.currentPage == nil)

    }
    func testProviderPressureAndInheritedTask() async throws {
        Fixture.releases = 0

        let m = await Fixture.make()
        let h = m.open(Edit(backend: true)) { _ in }
        _ = try await h.value()
        let backend = m.descriptor(for: Backend.self)!
        weak var api: (any API)?
        api = Fixture.api
        XCTAssertTrue(api != nil)
        let p = await Fixture.pick(m)
        m.handleMemoryPressure()
        await m.waitUntilIdle()
        XCTAssertTrue(api != nil)
        m.unload(backend)
        await m.waitUntilIdle()
        guard case .unloadRejected = m.lastError else {
            XCTFail("暂停页仍依赖该提供者")
            return
        }
        XCTAssertTrue(api != nil)
        m.unload(backend, policy: .cascade)
        await m.waitUntilIdle()
        do {
            _ = try await p.value
            XCTFail()
        } catch {}
        XCTAssertTrue(api == nil && m.retainedEntries.isEmpty && m.currentPage == nil)

        var child: Task<Bool, Never>?
        var router: ModuleRouter?
        var ready = false
        let cb = m.open(Edit()) { v in
            if v == "start" {
                child = Task { @MainActor in
                    while !ready { await Task.yield() }
                    return router!.emit(Edit.self, value: "stale")
                }
            }
        }
        _ = try await cb.value()
        router = m.currentRouter!
        XCTAssertTrue(router!.emit(Edit.self, value: "start"))
        _ = try await m.openAndWait(Edit())
        m.goBack()
        await m.waitUntilIdle()
        ready = true
        let old = await child!.value
        XCTAssertTrue(!old && router!.emit(Edit.self, value: "fresh"))

        let prev = m.presentationID!, receipt = m.activation
        _ = try await m.openAndWait(Edit())
        m.goBack()
        await m.waitUntilIdle()
        m.confirmNavigationDismissal(receipt)
        await m.waitUntilIdle()
        XCTAssertTrue(m.presentationID == prev)
        let legacy = await Fixture.make(0)
        _ = try await legacy.open(Edit()) { _ in XCTFail() }.value()
        let t = legacy.presentationID
        _ = try await legacy.openAndWait(Edit())
        legacy.goBack()
        await legacy.waitUntilIdle()
        XCTAssertTrue(
            legacy.presentationID != t && !legacy.currentRouter!.emit(Edit.self, value: "old")
        )

    }
    func testLazyDemandAndRetainedHistory() async throws {
        Fixture.releases = 0

        var options = ModoraConfiguration()
        options.navigation.retention = .retained(maximumDepth: 5)
        let m = ModoraManager(types: [LazyScreens.self, Local.self], configuration: options)
        m.connect(SceneContext())
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        _ = try await m.openAndWait(LazyPage())
        let obj = m.currentPage as! Model
        let r = m.currentRouter!
        let scope = m.pageScope!
        let initial = scope.values.count
        var ready = false
        var stale = false
        let task = r.task {
            while !ready { await Task.yield() }
            do {
                _ = try await obj.service.value
                stale = true
            } catch {}
        }!
        _ = try await m.openAndWait(Edit(id: 2))
        do {
            _ = try await obj.service.value
            XCTFail("暂停页不得首次构建服务")
        } catch {}
        m.goBack()
        await m.waitUntilIdle()
        ready = true
        await task.value
        XCTAssertTrue(!stale && scope.values.count == initial)
        var blocker: CheckedContinuation<Void, Never>?
        m.enqueue(.resolveService { await withCheckedContinuation { blocker = $0 } })
        for _ in 0..<10000 where blocker == nil { await Task.yield() }
        m.open(Edit(id: 7))
        m.goBack()
        let queued = Task { @MainActor in try await obj.service.value }
        for _ in 0..<10000 where m.scheduler.count < 3 { await Task.yield() }
        XCTAssertTrue(m.scheduler.count == 3)
        blocker!.resume()
        blocker = nil
        do {
            _ = try await queued.value
            XCTFail("旧激活周期不得写入服务")
        } catch {}
        await m.waitUntilIdle()
        XCTAssertTrue(m.currentPage as? Model === obj && scope.values.count == initial)

        let current = try await obj.service.value
        let cached = try await obj.service.value
        XCTAssertTrue(current === cached)

    }
    func testLoginRetargetAndCascadeIsolation() async throws {
        let a = await Fixture.make(10)
        let root = try await a.openAndWait(Edit(id: 0))
        let candidate = try await a.openAndWait(Edit(id: 1, backend: true))
        var kept = 0
        let active = try await a.open(Edit(id: 2)) { _ in kept += 1 }.value()
        let g = Gate()
        g.install(a)
        a.goBack()
        await g.wait()
        a.unload(a.descriptor(for: Backend.self)!, policy: .cascade)
        await a.waitUntilIdle()
        XCTAssertTrue(
            a.retainedEntries.map { $0.view.token } == [root] && a.presentationID == active
        )
        g.resolve()
        await a.waitUntilIdle()
        for _ in 0..<100 { await Task.yield() }
        await a.waitUntilIdle()
        XCTAssertTrue(
            a.presentationID == active && g.targets == [1]
                && a.currentRouter!.emit(Edit.self, value: "still") && kept == 1
        )

        a.popTo(candidate)
        await a.waitUntilIdle()
        XCTAssertTrue(a.presentationID == active)
        a.goBack()
        await a.waitUntilIdle()
        XCTAssertTrue(a.presentationID == root && a.number == 0)

        let positive = await Fixture.make()
        let orig = try await positive.openAndWait(Edit(id: 42))
        _ = try await positive.openAndWait(Edit(id: 43))
        let gate = Gate()
        gate.install(positive)
        positive.goBack()
        await gate.wait()
        gate.resolve()
        for _ in 0..<5000 where positive.presentationID != orig { await Task.yield() }
        await positive.waitUntilIdle()
        XCTAssertTrue(positive.presentationID == orig && gate.targets == [42, 42])

    }
    func testExactPopAndNativeRejection() async throws {
        let n = await Fixture.make(20)
        let q = Gate()
        q.approved = true
        q.install(n)
        var ids = [UUID]()
        for i in 1...9 { ids.append(try await n.openAndWait(Edit(id: i))) }
        n.popTo(ids[5])
        await n.waitUntilIdle()
        XCTAssertTrue(n.number == 6 && n.presentationID == ids[5] && n.retainedEntries.count == 5)
        n.shouldOpenRoute = { _ in false }
        n.popTo(ids[1])
        await n.waitUntilIdle()
        XCTAssertTrue(n.number == 6 && n.retainedEntries.count == 5)
        n.shouldOpenRoute = nil
        n.popTo(ids[1])
        await n.waitUntilIdle()
        n.popTo(ids[0])
        await n.waitUntilIdle()
        XCTAssertTrue(n.number == 1 && n.retainedEntries.isEmpty && q.targets == [6, 2, 2, 1])

        let dependent = await Fixture.make()
        _ = try await dependent.openAndWait(Edit(backend: true))
        var dead = 0
        let dr = dependent.currentRouter!
        _ = try await dr.open(Edit()) { _ in dead += 1 }.value()
        let child = dependent.currentRouter!
        dependent.unload(dependent.descriptor(for: Backend.self)!, policy: .cascade)
        await dependent.waitUntilIdle()
        XCTAssertTrue(
            dependent.currentPage == nil && !child.emit(Edit.self, value: "orphan") && dead == 0
        )

        q.reject = true
        _ = try await n.openAndWait(Edit(id: 8))
        n.goBack()
        await n.waitUntilIdle()
        XCTAssertTrue(n.number == 8)
        let oldRouter = n.currentRouter!
        n.confirmNavigationDismissal(n.activation)
        XCTAssertTrue(!oldRouter.emit(Edit.self, value: "lost"))
        await n.waitUntilIdle()
        XCTAssertTrue(n.currentPage == nil && n.retainedEntries.isEmpty && !n.canGoBack)

    }
    func testBurstWithReplacement() async throws {
        let fast = await Fixture.make(10)
        let start = Fixture.releases
        let first = try await fast.openAndWait(Edit())
        for i in 1...150 {
            fast.open(Edit(id: i))
            fast.replace(Edit(id: i + 1))
            fast.goBack()
            await fast.waitUntilIdle()
            XCTAssertTrue(
                fast.presentationID == first && fast.retainedEntries.isEmpty
                    && Fixture.releases - start == 2 * i
            )
        }
        fast.resetSession()
        await fast.waitUntilIdle()
        XCTAssertTrue(Fixture.releases - start == 301)

    }
    func testRecordingAndTaskInvalidation() async throws {
        let rec = NavigationRecorder(), values = CallbackRecorder<String>()
        let m = ModoraManager.testing(types: [Screens.self, Local.self], navigator: rec) {
            $0.configuration.navigation.retention = .retained(maximumDepth: 3)
        }
        let token = try await m.open(Edit()) { values.record($0) }.value()
        let router = try XCTUnwrap(m.currentRouter)
        let work = try XCTUnwrap(
            router.task {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                XCTAssertFalse(router.emit(Edit.self, value: "obsolete"))
            }
        )
        XCTAssertEqual(m.diagnosticSnapshot().pageTaskCount, 1)
        _ = try await m.openAndWait(Edit())
        XCTAssertTrue(work.isCancelled)
        await work.value
        let snapshot = m.diagnosticSnapshot()
        XCTAssertEqual(snapshot.subscriptionCount, 1)
        XCTAssertEqual(snapshot.retainedPageCount, 1)
        m.popToRoot()
        await m.waitUntilIdle()
        XCTAssertEqual(rec.returned, [token])
        XCTAssertTrue(router.emit(Edit.self, value: "new"))
        XCTAssertEqual(values.values, ["new"])
        m.resetSession()
        await m.waitUntilIdle()
        XCTAssertEqual(m.diagnosticSnapshot().scopeCount, 0)
    }
}
@MainActor
private final class DelayedBackReview: RouteInterceptor {
    var onHold: CheckedContinuation<RouteDecision, Never>?
    func intercept(_ c: RouteInterceptionContext) async throws -> RouteDecision {
        if case .back = c.intent { return await withCheckedContinuation { onHold = $0 } }
        return .allow
    }
}

extension RetainedNavigationTests {
    /// 审核期间只锁定当前窗口，过期回执不能再次消费恢复后的页面。
    func testNativeReviewIsLocalAndReceiptCannotBeReplayed() async throws {
        let m = await Fixture.make(), b = await Fixture.make()
        let gate = DelayedBackReview()
        m.setRouteInterceptors([gate])
        for i in 0..<40 {
            if m.currentPage == nil { _ = try await m.openAndWait(Edit()) }
            let id = try await m.openAndWait(Edit(id: i))
            let receipt = try XCTUnwrap(m.navigationReceipt)
            m.confirmNavigationDismissal(receipt)
            for _ in 0..<5000 where gate.onHold == nil { await Task.yield() }
            let continuation = try XCTUnwrap(gate.onHold)
            let competing = m.submit(Edit(id: 99))
            do {
                _ = try await competing.value()
                XCTFail("overwrote pending review")
            } catch RequestFailure.unavailable {}
            _ = try await b.openAndWait(Edit(id: 50))
            b.resetSession()
            await b.waitUntilIdle()
            XCTAssertTrue(m.presentationID == id)
            gate.onHold = nil
            continuation.resume(returning: i % 2 == 0 ? .allow : .reject)
            await m.waitUntilIdle()
            XCTAssertTrue((m.presentationID == nil) == (i % 2 == 1) && m.pendingNative == nil)
            if m.currentPage == nil { _ = try await m.openAndWait(Edit()) }
            let survivor = m.presentationID
            m.confirmNavigationDismissal(receipt)
            await m.waitUntilIdle()
            XCTAssertTrue(m.presentationID == survivor)
        }
    }
}

extension RetainedNavigationTests {
    /// 子应用及兄弟路由均保留，仅卸载路由组。已被删除的访问不能成为隐式返回目标。
    func testUnloadAttachedGroupOnlyRemovesItsRetainedEntries() async throws {
        var configuration = ModoraConfiguration()
        configuration.navigation.retention = .retained(maximumDepth: 4)
        let manager = ModoraManager(
            types: [InlineApp.self, ExtraRoutes.self, RouteSource.self],
            configuration: configuration
        )
        let first = try await manager.openAndWait(InlineRequest())
        let removed = try await manager.openAndWait(ExtraRequest())
        let current = try await manager.openAndWait(InlineRequest())
        let group = try XCTUnwrap(manager.descriptor(for: ExtraRoutes.self))
        manager.unload(group, policy: .cascade)
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.presentationID, current)
        XCTAssertEqual(manager.retainedPresentations.map(\.token), [first])
        manager.popTo(removed)
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.presentationID, current)
        manager.goBack()
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.presentationID, first)
    }
}

private struct MergeablePage: CoalescingRoute {
    var coalescingKey: AnyHashable { ObjectIdentifier(Self.self) }
}

@RouteProvider
private enum MergeablePages {
    @Route
    static func show(_ request: MergeablePage) -> Int { 1 }
}

extension RetainedNavigationTests {
    /// 宿主与页面同时提交相同参数。页面任务在首次切换后失效，不能借宿主的成功回执完成。
    func testPageTaskCannotJoinHostRequest() async throws {
        var configuration = ModoraConfiguration()
        configuration.navigation.retention = .retained(maximumDepth: 2)
        let manager = ModoraManager(types: [MergeablePages.self], configuration: configuration)
        _ = try await manager.openAndWait(MergeablePage())
        let router = try XCTUnwrap(manager.currentRouter)
        var page: NavigationRequest?
        var host: NavigationRequest?
        let job = try XCTUnwrap(
            router.task {
                host = PageActivation.$epoch.withValue(nil) {
                    manager.submit(MergeablePage())
                }
                page = manager.submit(MergeablePage())
            }
        )
        await job.value
        await manager.waitUntilIdle()
        _ = try await XCTUnwrap(host).value()
        do {
            _ = try await XCTUnwrap(page).value()
            XCTFail("旧激活周期不能共享成功回执")
        } catch RequestFailure.replaced {}
    }

    /// 未连接 Scene 的普通 Swift 宿主释放时，活动任务也应收到取消。
    func testReleasingManagerCancelsPageTasks() async throws {
        var owner: ModoraManager? = await Fixture.make()
        weak var released: ModoraManager?
        released = owner
        _ = try await owner?.openAndWait(Edit())
        await owner?.waitUntilIdle()
        let job = try XCTUnwrap(
            owner?.currentRouter?.task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        )
        await Task.yield()
        owner = nil
        for _ in 0..<1000 where released != nil { await Task.yield() }
        XCTAssertNil(released)
        XCTAssertTrue(job.isCancelled)
        job.cancel()
        await job.value
    }
}
