import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

private struct WindowRoute: ModuleRoute {
    let value: Int
    let payload: NSObject?
    init(_ value: Int = 0, payload: NSObject? = nil) {
        self.payload = payload
        self.value = value
    }
}

@MainActor
private final class WindowApp: SubApplication {
    var trace: [String] = []
    func sceneWillEnterForeground() {
        trace.append("foreground")
    }
    func sceneDidBecomeActive() {
        trace.append("active")
    }
    func sceneWillResignActive() {
        trace.append("inactive")
    }
    func sceneDidEnterBackground() {
        trace.append("background")
    }
    static var onDisconnect: (() -> Void)?
    static var onEnter: (() -> Void)?
    static var suspend = false
    static var gate: CheckedContinuation<Void, Never>?
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(WindowRoute.self) { (_: WindowApp, route, _) in
                route.value
            }
        ]
    }
    func prepare() async throws {
        if Self.suspend {
            await withCheckedContinuation {
                Self.gate = $0
            }
        }
    }
    func sceneDidDisconnect() {
        trace.append("disconnect")
        Self.onDisconnect?()
    }
    func subAppDidEnter() {
        Self.onEnter?()
    }
}

@MainActor
private final class WindowObserver: ModuleNavigator {
    var values = [Int]()
    func navigate(_ change: ModuleNavigation) {
        if let value = change.presentation?.page as? Int {
            values.append(value)
        }
    }
}

@MainActor
final class SceneIsolationTests: XCTestCase {
    private func make(
        _ timing: NavigationTimingPolicy = .whenActive,
        _ observer: WindowObserver? = nil
    ) -> ModoraManager {
        ModoraManager(
            types: [WindowApp.self],
            configuration: .init(navigation: .init(timing: timing)),
            navigator: observer ?? WindowObserver()
        )
    }

    /// 重复阶段与短暂失活不会重复进入前台。直接断开也不会伪造进入后台。
    func testPhaseSequenceAndDuplicateSuppression() async throws {
        let m = make(.automatic)
        m.connect(SceneContext())
        m.open(WindowRoute())
        await m.waitUntilIdle()
        let app = try XCTUnwrap(m.instances.values.first as? WindowApp)
        for state: SceneActivationState in [
            .foregroundInactive, .foregroundActive, .foregroundInactive, .foregroundActive,
            .background, .foregroundActive
        ] {
            m.transition(to: state)
            m.transition(to: state)
        }
        await m.waitUntilIdle()
        m.disconnect()
        m.disconnect()
        await m.waitUntilIdle()
        XCTAssertEqual(
            app.trace,
            [
                "foreground", "active", "inactive", "active", "inactive", "background",
                "foreground", "active", "inactive", "disconnect"
            ]
        )
    }

    /// 等待返回不提前消费历史，恢复时只返回一次。
    func testBackWaitsForActivation() async {
        let m = make()
        m.connect(SceneContext())
        m.transition(to: .foregroundActive)
        m.open(WindowRoute(1))
        m.open(WindowRoute(2))
        await m.waitUntilIdle()
        m.transition(to: .foregroundInactive)
        m.goBack()
        m.goBack()
        await m.waitUntilIdle()
        XCTAssertTrue(m.canGoBack)
        XCTAssertEqual(m.currentPage as? Int, 2)
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        XCTAssertEqual(m.currentPage as? Int, 1)
        XCTAssertFalse(m.canGoBack)
    }

    /// 路由参数可能引用外部资源，覆盖和断开均必须释放等待位。
    func testWaitingPayloadIsReleasedOnReplacementAndDisconnect() async {
        let m = make()
        m.connect(SceneContext())
        weak var first: NSObject?
        weak var second: NSObject?
        do {
            let object = NSObject()
            first = object
            m.open(WindowRoute(payload: object))
        }
        await m.waitUntilIdle()
        XCTAssertNotNil(first)
        do {
            let object = NSObject()
            second = object
            m.open(WindowRoute(payload: object))
        }
        await m.waitUntilIdle()
        XCTAssertNil(first)
        XCTAssertNotNil(second)
        m.disconnect()
        await m.waitUntilIdle()
        XCTAssertNil(second)
    }

    func testPlainAndConnectedHaveDistinctPermissions() async throws {
        let m = make()
        XCTAssertEqual(m.lifecycleSnapshot.connectionState, .unconnected)
        m.transition(to: .background)
        m.open(WindowRoute(1))
        await m.waitUntilIdle()
        let token = try XCTUnwrap(m.presentationID)
        m.connect(SceneContext())
        await m.waitUntilIdle()
        XCTAssertEqual(m.presentationID, token)
        XCTAssertEqual(m.sceneConnectionState, .connected)
        XCTAssertEqual(m.sceneActivationState, .unattached)
        XCTAssertFalse(m.canOpen(WindowRoute()))
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        XCTAssertTrue(m.canOpen(WindowRoute()))
        m.transition(to: .background)
        XCTAssertFalse(m.canOpen(WindowRoute()))
        let result = try await m.resolve(WindowRoute(9), as: Int.self)
        XCTAssertEqual(result, 9)
        XCTAssertEqual(m.presentationID, token)
        m.disconnect()
        await m.waitUntilIdle()
        XCTAssertEqual(m.lifecycleSnapshot.connectionState, .disconnected)
        XCTAssertNil(m.lifecycleSnapshot.scene)
        XCTAssertNil(m.presentationID)
    }

    func testSameSessionNewAttachmentRejectsOldOwner() async {
        let m = make(.automatic)
        let a = SceneContext(), b = SceneContext(id: a.id)
        XCTAssertEqual(a, b)
        m.connect(a)
        m.open(WindowRoute())
        await m.waitUntilIdle()
        m.connect(b)
        XCTAssertTrue(m.isCurrentScene(a))
        m.attachScene(b)
        XCTAssertFalse(m.canOpen(WindowRoute()))
        m.disconnect(ifCurrent: a)
        await m.waitUntilIdle()
        XCTAssertNil(m.presentationID)
        XCTAssertTrue(m.isCurrentScene(b))
        XCTAssertTrue(m.canOpen(WindowRoute()))
        m.disconnect()
        XCTAssertFalse(m.canOpen(WindowRoute()))
        m.connect(SceneContext(id: b.id))
        m.disconnect(ifCurrent: b)
        await m.waitUntilIdle()
        XCTAssertTrue(m.sceneConnectionState.isConnected)
    }

    func testDisconnectCannotWriteToReplacement() async {
        let m = make(.automatic)
        m.connect(SceneContext())
        m.open(WindowRoute())
        await m.waitUntilIdle()
        var child: Task<Void, Never>?
        WindowApp.onDisconnect = {
            XCTAssertFalse(m.canOpen(WindowRoute()))
            m.open(WindowRoute(1))
            child = Task {
                m.open(WindowRoute(2))
                m.disconnect()
            }
        }
        defer {
            WindowApp.onDisconnect = nil
        }
        m.connect(SceneContext())
        await m.waitUntilIdle()
        XCTAssertNotNil(child)
        await child?.value
        await m.waitUntilIdle()
        XCTAssertTrue(m.sceneConnectionState.isConnected)
        XCTAssertNil(m.presentationID)
    }

    func testQueuedRouterMustStillOwnItsPage() async throws {
        let m = make(.automatic)
        m.connect(SceneContext())
        m.open(WindowRoute(1))
        await m.waitUntilIdle()
        let old = try XCTUnwrap(m.currentRouter)
        m.open(WindowRoute(2))
        old.open(WindowRoute(3))
        await m.waitUntilIdle()
        XCTAssertEqual(m.currentPage as? Int, 2)
    }

    /// 用 continuation 精确停在事务中间，避免依赖固定睡眠时间或调度顺序。
    func testBackgroundDuringPreparation() async {
        for timing in [NavigationTimingPolicy.automatic, .whenActive] {
            let observer = WindowObserver()
            let m = make(timing, observer)
            m.connect(SceneContext())
            m.transition(to: .foregroundActive)
            WindowApp.suspend = true
            m.open(WindowRoute(7))
            while WindowApp.gate == nil {
                await Task.yield()
            }
            m.transition(to: .background)
            WindowApp.suspend = false
            WindowApp.gate?.resume()
            WindowApp.gate = nil
            await m.waitUntilIdle()
            XCTAssertNil(m.presentationID)
            XCTAssertFalse(m.canGoBack)
            XCTAssertTrue(observer.values.isEmpty)
            m.transition(to: .foregroundActive)
            await m.waitUntilIdle()
            XCTAssertEqual(observer.values, timing == .automatic ? [] : [7])
        }
    }

    func testReentrantBackgroundDelaysNavigator() async {
        let observer = WindowObserver()
        let m = make(.whenActive, observer)
        m.connect(SceneContext())
        m.transition(to: .foregroundActive)
        WindowApp.onEnter = {
            m.transition(to: .background)
        }
        defer {
            WindowApp.onEnter = nil
        }
        m.open(WindowRoute(4))
        await m.waitUntilIdle()
        XCTAssertTrue(observer.values.isEmpty)
        m.transition(to: .foregroundInactive)
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        XCTAssertEqual(observer.values, [4])
    }

    func testWaitingRequestInvalidation() async throws {
        for operation in 0..<4 {
            let m = make()
            m.connect(SceneContext())
            m.open(WindowRoute())
            await m.waitUntilIdle()
            let entry = try XCTUnwrap(m.descriptor(for: WindowApp.self))
            switch operation {
            case 0:
                m.unload(entry)
                m.enable(entry)
            case 1: m.resetSession()
            case 2:
                m.setPaused(true)
                m.setPaused(false)
            default: m.connect(SceneContext())
            }
            m.transition(to: .foregroundActive)
            await m.waitUntilIdle()
            XCTAssertNil(m.presentationID)
            XCTAssertTrue(m.canOpen(WindowRoute()))
        }
    }

    func testBurstAndIndependentWindows() async {
        let observer = WindowObserver()
        let m = make(.whenActive, observer), other = make()
        m.connect(SceneContext())
        m.transition(to: .foregroundInactive)
        other.connect(SceneContext())
        other.transition(to: .foregroundActive)
        other.open(WindowRoute(1))
        for i in 1...2000 {
            m.open(WindowRoute(i))
        }
        await m.waitUntilIdle()
        await other.waitUntilIdle()
        XCTAssertTrue(m.instances.isEmpty)
        XCTAssertNil(m.lastError)
        XCTAssertTrue(m.sceneActivationState.isForeground)
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        XCTAssertEqual(observer.values, [2000])
        weak var instance: WindowApp?
        instance = m.instances.values.first as? WindowApp
        XCTAssertNotNil(instance)
        for _ in 0..<500 {
            m.disconnect()
            m.connect(SceneContext())
            m.transition(to: .foregroundActive)
        }
        await m.waitUntilIdle()
        XCTAssertNil(instance)
        XCTAssertEqual(other.currentPage as? Int, 1)
        XCTAssertTrue(other.sceneActivationState.isActive)
    }
}

extension SceneIsolationTests {
    func testReceiptWaitsForReentrantSceneDelivery() async throws {
        let observer = WindowObserver()
        let manager = make(.whenActive, observer)
        manager.connect(SceneContext())
        manager.transition(to: .foregroundActive)
        WindowApp.onEnter = { manager.transition(to: .background) }
        defer { WindowApp.onEnter = nil }
        let request = manager.submit(WindowRoute(4))
        await manager.waitUntilIdle()
        XCTAssertTrue(observer.values.isEmpty)
        XCTAssertFalse(request.isFinished)
        manager.transition(to: .foregroundActive)
        let token = try await request.value()
        XCTAssertEqual(token, manager.presentationID)
        XCTAssertEqual(observer.values, [4])
    }

    func testCancelledPayloadIsReleasedBeforeHeadReturns() async throws {
        let manager = make(.automatic)
        WindowApp.suspend = true
        defer {
            WindowApp.suspend = false
            WindowApp.gate?.resume()
            WindowApp.gate = nil
        }
        manager.open(WindowRoute())
        for _ in 0..<1000 where WindowApp.gate == nil { await Task.yield() }
        XCTAssertNotNil(WindowApp.gate)
        weak var probe: NSObject?
        for _ in 0..<1000 {
            let object = NSObject()
            probe = object
            let request = manager.submit(WindowRoute(payload: object))
            request.cancel()
        }
        XCTAssertNil(probe)
        XCTAssertEqual(manager.diagnosticSnapshot().pendingCommands, 0)
        WindowApp.suspend = false
        WindowApp.gate?.resume()
        WindowApp.gate = nil
        await manager.waitUntilIdle()
    }
}
