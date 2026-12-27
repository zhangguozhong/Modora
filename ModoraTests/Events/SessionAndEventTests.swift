import XCTest
import SwiftUI
import ModoraSwiftUI
@testable import ModoraCore
@testable import ModoraModule
import ModoraRouter
import ModoraService

private final class SceneWarmup: BizModule {
    static var launchPolicy: ModuleLaunchPolicy {
        .sceneConnection
    }
    static var starts = 0
    func prepare() async throws {
        Self.starts += 1
    }
}

private final class SessionWarmup: BizModule {
    static var launchPolicy: ModuleLaunchPolicy {
        .sessionStart
    }
    static var action: (() -> Void)?
    func moduleDidCreate() {
        Self.action?()
    }
}

private final class Target: SubApplication {}

private final class Callback: BizModule, RemoteNotificationHandling, NotificationResponseHandling {
    static var run: (() -> Void)?
    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        Self.run?()
        return .handled
    }
}

private final class IndependentCleanup: BizModule {
    static var releases = 0
    func moduleWillDestroy() {
        Self.releases += 1
    }
}

private protocol Resource: AnyObject {}

private final class Provider: BizModule, Resource {
    static var provides: [Any.Type] {
        [Resource.self]
    }
    static var releases = 0
    func moduleWillDestroy() {
        Self.releases += 1
    }
}

private final class Blocked: BizModule, ShortcutHandling {
    static var gate: CheckedContinuation<Void, Never>?
    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }

    func inject(_ context: InjectionContext) throws {
        let _: Resource = try context.resolve(Resource.self)
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        await withCheckedContinuation {
            Self.gate = $0
        }
        return .handled
    }
}

private final class Adjustable: BizModule, RemoteNotificationHandling {
    static var policy: ModuleRetentionPolicy = .memoryPressure
    static var retentionPolicy: ModuleRetentionPolicy {
        policy
    }

    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        .newData
    }
}

final class SessionAndEventTests: XCTestCase {
    /// 不在命令之间等待。只有这样才能覆盖旧连接尚未出队就被替换的情况。
    @MainActor
    func testObsoleteWarmup() async {
        let m = ModoraManager(types: [SceneWarmup.self])
        SceneWarmup.starts = 0
        m.connect(SceneContext())
        m.disconnect()
        m.connect(SceneContext())
        await m.waitUntilIdle()
        XCTAssertEqual(SceneWarmup.starts, 1)
    }

    @MainActor
    func testLogoutDuringLogin() async {
        let m = ModoraManager(types: [SessionWarmup.self, SceneWarmup.self])
        m.connect(SceneContext())
        await m.waitUntilIdle()
        m.resetSession()
        await m.waitUntilIdle()
        SceneWarmup.starts = 0
        SessionWarmup.action = {
            m.resetSession()
        }
        defer {
            SessionWarmup.action = nil
        }
        m.startSession()
        await m.waitUntilIdle()
        XCTAssertEqual(SceneWarmup.starts, 0)
        XCTAssertTrue(m.instances.isEmpty)
    }

    @MainActor
    func testHostCallbackRestoresPermissions() async {
        let a = ModoraManager(types: [Callback.self])
        let b = ModoraManager(types: [Target.self])
        Callback.run = {
            a.resetSession()
        }
        defer {
            Callback.run = nil
        }
        let result: EventResult = await withCheckedContinuation { c in
            a.send(.remoteNotification([:])) {
                b.open(b.modules[0])
                c.resume(returning: $0)
            }
        }
        await b.waitUntilIdle()
        XCTAssertEqual(result, .cancelled)
        XCTAssertNotNil(b.activeModuleID)
    }

    @MainActor
    func testNotificationHandoff() async {
        let context = ApplicationContext()
        let a = ModoraManager(types: [Callback.self], applicationContext: context)
        let b = ModoraManager(types: [Callback.self], applicationContext: context)
        a.connect(SceneContext())
        b.connect(SceneContext())
        await a.waitUntilIdle()
        await b.waitUntilIdle()
        var executions = 0
        Callback.run = {
            executions += 1
        }
        defer {
            Callback.run = nil
        }
        let time = Date()
        var results: [EventResult] = []
        for m in [a, b] {
            m.receiveNotificationResponse(
                requestID: "r",
                deliveredAt: time,
                action: "open",
                payload: [:]
            ) {
                results.append($0)
            }
        }
        a.disconnect()
        let end = ProcessInfo.processInfo.systemUptime + 2
        while results.count < 2 && ProcessInfo.processInfo.systemUptime < end {
            await Task.yield()
        }
        XCTAssertEqual(results, [.handled, .handled])
        XCTAssertEqual(executions, 1)
        XCTAssertTrue(a.instances.isEmpty)
    }

    /// 悬挂的消费者应阻止直接提供者释放，但不能拖住另一个独立分支。
    @MainActor
    func testIndependentCleanupCleanup() async {
        let m = ModoraManager(types: [Blocked.self, Provider.self, IndependentCleanup.self])
        IndependentCleanup.releases = 0
        Provider.releases = 0
        m.start(IndependentCleanup.self)
        m.send(.shortcut("hold", [:]))
        let end = ProcessInfo.processInfo.systemUptime + 2
        while Blocked.gate == nil && ProcessInfo.processInfo.systemUptime < end {
            await Task.yield()
        }
        guard let gate = Blocked.gate else {
            return XCTFail("未进入处理器")
        }
        Blocked.gate = nil
        weak var independent: (any ApplicationModule)?
        independent = m.instances[m.modules[2].id]
        m.unload(m.modules[1], policy: .cascade)
        m.unload(m.modules[2])
        await m.waitUntilIdle()
        XCTAssertNil(independent)
        XCTAssertEqual(IndependentCleanup.releases, 1)
        XCTAssertEqual(Provider.releases, 0)
        gate.resume()
        await m.waitForCleanup()
        XCTAssertEqual(Provider.releases, 1)
    }

    @MainActor
    func testLogoutBeforeQueuedConnect() async {
        let m = ModoraManager(types: [SceneWarmup.self])
        SceneWarmup.starts = 0
        m.connect(SceneContext())
        m.resetSession()
        await m.waitUntilIdle()
        XCTAssertEqual(SceneWarmup.starts, 0)
        m.startSession()
        await m.waitUntilIdle()
        XCTAssertEqual(SceneWarmup.starts, 1)
    }

    @MainActor
    func testDelayedRootReleaseDoesNotDisconnectReplacement() async {
        let m = ModoraManager(types: [SceneWarmup.self])
        let old = SceneContext(), new = SceneContext()
        m.connect(old)
        m.connect(new)
        m.disconnect(ifCurrent: old)
        await m.waitUntilIdle()
        XCTAssertEqual(m.lifecycleSnapshot.scene, new)
        m.disconnect(ifCurrent: new)
        await m.waitUntilIdle()
        XCTAssertNil(m.lifecycleSnapshot.scene)
        XCTAssertTrue(m.instances.isEmpty)
    }

    @MainActor
    func testBurstBalancesAllTargets() async {
        let m = ModoraManager(types: [Callback.self])
        var results = [EventResult]()
        let count = 300
        for index in 0..<count {
            let id = m.send(.remoteNotification([:])) {
                results.append($0)
            }
            if index.isMultiple(of: 3) {
                m.cancelEvent(id)
            }
        }
        let end = ProcessInfo.processInfo.systemUptime + 3
        while results.count < count && ProcessInfo.processInfo.systemUptime < end {
            await Task.yield()
        }
        await m.waitUntilIdle()
        XCTAssertEqual(
            results.filter {
                $0 == .cancelled
            }.count,
            count / 3
        )
        XCTAssertEqual(
            results.filter {
                $0 == .handled
            }.count,
            count - count / 3
        )
        XCTAssertFalse(m.events.isBusy(m.modules[0].id))
        XCTAssertTrue(m.events.pending.isEmpty)
    }

    @MainActor
    func testSwiftUIHostAndReleaseDuringPreparation() async {
        let m = ModoraManager(types: [SceneWarmup.self])
        let root = ModuleHostView(m).modoraLifecycle(m)
        let scene = SceneContext()
        m.connect(scene)
        m.disconnect(ifCurrent: scene)
        await m.waitForCleanup()
        XCTAssertNil(m.lifecycleSnapshot.scene)
        withExtendedLifetime(root) {
            XCTAssertTrue(m.instances.isEmpty)
        }
    }

    @MainActor
    func testMixedPoliciesAndRuntimeChanges() async {
        let m = ModoraManager(types: [Adjustable.self, Callback.self])
        defer {
            Adjustable.policy = .memoryPressure
        }
        for policy in [ModuleRetentionPolicy.idle(seconds: 60), .memoryPressure, .whenUnused] {
            Adjustable.policy = policy
            let result: EventResult = await withCheckedContinuation { c in
                m.send(.remoteNotification([:])) {
                    c.resume(returning: $0)
                }
            }
            await m.waitUntilIdle()
            XCTAssertEqual(result, .newData)
            XCTAssertFalse(m.events.isBusy(m.modules[0].id))
            XCTAssertEqual(m.reclamationTimer.needsUpdate, policy == .idle(seconds: 60))
            XCTAssertEqual(m.instances.count, policy == .whenUnused ? 1 : 2)
        }
        m.handleMemoryPressure()
        await m.waitForCleanup()
        XCTAssertTrue(m.instances.isEmpty)
    }

    @MainActor
    func testNoReplayOnceNotificationStarted() async {
        let app = ApplicationContext()
        let a = ModoraManager(types: [Callback.self], applicationContext: app)
        let b = ModoraManager(types: [Callback.self], applicationContext: app)
        var invocations = 0
        Callback.run = {
            invocations += 1
            a.resetSession()
        }
        defer {
            Callback.run = nil
        }
        let time = Date()
        var results = [EventResult]()
        for manager in [a, b] {
            manager.receiveNotificationResponse(
                requestID: "notice",
                deliveredAt: time,
                action: "tap",
                payload: [:]
            ) {
                results.append($0)
            }
        }
        let end = ProcessInfo.processInfo.systemUptime + 2
        while results.count < 2 && ProcessInfo.processInfo.systemUptime < end {
            await Task.yield()
        }
        await a.waitForCleanup()
        await b.waitUntilIdle()
        XCTAssertEqual(invocations, 1)
        XCTAssertEqual(results, [.cancelled, .cancelled])
        XCTAssertTrue(b.instances.isEmpty)
    }

    @MainActor
    func testNestedCompletionCannotReviveInvalidCaller() async {
        let origin = ModoraManager(types: [Callback.self])
        let other = ModoraManager(types: [Target.self])
        let receiver = ModoraManager(types: [])
        var nested = false
        Callback.run = {
            receiver.send(.remoteNotification([:])) { _ in
                nested = true
                other.open(other.modules[0])
            }
            origin.resetSession()
        }
        defer {
            Callback.run = nil
        }
        let _: EventResult = await withCheckedContinuation { c in
            origin.send(.remoteNotification([:])) {
                c.resume(returning: $0)
            }
        }
        await receiver.waitUntilIdle()
        await other.waitUntilIdle()
        XCTAssertTrue(nested)
        XCTAssertNil(other.activeModuleID)
    }
}
