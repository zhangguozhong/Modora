import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import Foundation
import XCTest

@MainActor
private final class Screen: SubApplication {
    static var trace = [String]()
    static var reset: (() -> Void)?
    func subAppWillEnter() {
        Self.trace.append("will")
        Self.reset?()
    }

    func subAppDidEnter() {
        Self.trace.append("did")
    }

    func moduleWillDestroy() {
        Self.trace.append("destroy")
    }

    func sceneDidDisconnect() {
        Self.trace.append("disconnect")
    }
}

@MainActor
private final class Delayed: SubApplication {
    static var started = false
    func prepare() async throws {
        Self.started = true
        try await Task.sleep(nanoseconds: 70_000_000)
    }

    func subAppDidEnter() {
        Screen.trace.append("lateEntry")
    }

    func sceneDidDisconnect() {
        Screen.trace.append("disconnect")
    }
}

@MainActor
private final class Fast: BizModule, RemoteNotificationHandling, ShortcutHandling {
    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        .newData
    }
}

@MainActor
private final class Slow: BizModule, RemoteNotificationHandling {
    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        try await Task.sleep(nanoseconds: 500_000_000)
        return .handled
    }
}

@MainActor
private final class Shared {
    var changed = false
}
@MainActor
private final class Owner: BizModule {
    static var factories: [ServiceFactory] {
        [
            .init(Shared.self, scope: .application) {
                Shared()
            }
        ]
    }

    func moduleWillDestroy() {
        Screen.trace.append("owner")
    }
}

@MainActor
private final class Client: BizModule {
    var resource: Shared?
    func inject(_ services: InjectionContext) throws {
        resource = try services.resolve(Shared.self)
    }

    func moduleWillDestroy() {
        Screen.trace.append("client")
    }
}

@MainActor
private final class Warm: BizModule {
    static var launchPolicy: ModuleLaunchPolicy {
        .sceneConnection
    }
    static var events = [String]()
    func moduleDidCreate() {
        Self.events.append("created")
    }

    func moduleWillDestroy() {
        Self.events.append("destroyed")
    }
}

/// 直接使用公共 API，不依赖内部队列实现。所有时序测试都不在相邻命令之间人为等待。
final class LifecycleAndDependencyTests: XCTestCase {
    /// 让出主执行器供被测任务运行。若事件没有到达，报告调用位置，避免 CI 永久等待。
    @MainActor
    private func reached(
        _ condition: () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                XCTFail("未在期限内到达预期状态", file: file, line: line)
                return false
            }
            await Task.yield()
        }
        return true
    }

    @MainActor
    func testReconnectAndColdShortcut() async {
        let m = ModoraManager(types: [Fast.self])
        m.connect(SceneContext(id: "A"))
        await m.waitUntilIdle()
        m.disconnect()
        m.connect(SceneContext(id: "B"))
        let result: EventResult = await withCheckedContinuation { c in
            m.send(.shortcut("B", [:])) {
                c.resume(returning: $0)
            }
        }
        await m.waitUntilIdle()
        XCTAssertEqual(result, .newData)
        XCTAssertEqual(m.lifecycleSnapshot.scene?.id, "B")
    }

    @MainActor
    func testEnableImmediatelyBeforeSend() async {
        let m = ModoraManager(types: [Fast.self])
        m.unload(m.modules[0])
        await m.waitUntilIdle()
        m.enable(m.modules[0])
        let result: EventResult = await withCheckedContinuation { c in
            m.send(.shortcut("B", [:])) {
                c.resume(returning: $0)
            }
        }
        XCTAssertEqual(result, .newData)
    }

    @MainActor
    func testPartialSuccessOnDeadline() async {
        let m = ModoraManager(types: [Fast.self, Slow.self])
        let result: EventResult = await withCheckedContinuation { c in
            m.send(.remoteNotification([:]), timeout: 0.05) {
                c.resume(returning: $0)
            }
        }
        XCTAssertEqual(result, .newData)
    }

    @MainActor
    func testResetDuringWillEnter() async {
        let m = ModoraManager(types: [Screen.self])
        Screen.trace = []
        Screen.reset = {
            m.resetSession()
        }
        defer {
            Screen.reset = nil
        }
        m.open(m.modules[0])
        await m.waitUntilIdle()
        XCTAssertEqual(Screen.trace, ["will", "destroy"])
        XCTAssertNil(m.activeModuleID)
        XCTAssertFalse(m.canGoBack)
    }

    @MainActor
    func testDisconnectInterruptsPrepare() async {
        let m = ModoraManager(types: [Delayed.self])
        Screen.trace = []
        Delayed.started = false
        m.connect(SceneContext())
        m.open(m.modules[0])
        guard
            await reached({
                Delayed.started
            })
        else {
            return
        }
        m.disconnect()
        await m.waitUntilIdle()
        XCTAssertFalse(Screen.trace.contains("lateEntry"))
        XCTAssertTrue(m.instances.isEmpty)
    }

    @MainActor
    func testFactoryOrderAcrossReleasePaths() async {
        for mode in 0..<4 {
            let m = ModoraManager(
                types: [Owner.self, Client.self],
                applicationContext: ApplicationContext()
            )
            Screen.trace = []
            m.connect(SceneContext())
            m.start(Client.self)
            m.start(Owner.self)
            await m.waitUntilIdle()
            switch mode {
            case 0: m.unload(m.modules[0], policy: .cascade)
            case 1: m.resetSession()
            case 2: m.disconnect()
            default: m.destroyAllInstances()
            }
            await m.waitUntilIdle()
            XCTAssertEqual(Screen.trace, ["client", "owner"])
        }
    }
}

private final class Uncommitted: BizModule {
    static var pending = false
    static var gate: CheckedContinuation<Void, Never>?
    var state: Shared?
    func inject(_ context: InjectionContext) throws {
        state = try context.resolve(Shared.self)
    }

    func prepare() async throws {
        state?.changed = true
        Self.pending = true
        await withCheckedContinuation {
            Self.gate = $0
        }
        throw CancellationError()
    }
}

private final class SessionWorker: BizModule {
    static var launchPolicy: ModuleLaunchPolicy {
        .sessionStart
    }
}

private final class Notices: BizModule, NotificationResponseHandling {
    static var count = 0
    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        Self.count += 1
        return .handled
    }
}

private final class Stubborn: BizModule, BackgroundTaskHandling {
    static var gate: CheckedContinuation<Void, Never>?
    static var callback: (() -> Void)?
    static var trace = [String]()
    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }

    func inject(_ context: InjectionContext) throws {
        try context.onRelease {
            Self.trace.append("release")
        }
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        // 模拟尚未支持 Swift 任务取消的第三方异步接口。
        await withCheckedContinuation {
            Self.gate = $0
        }
        Self.callback?()
        Self.trace.append("returned")
        return .handled
    }

    func moduleWillDestroy() {
        Self.trace.append("destroy")
    }
}

private final class ResetOnExit: SubApplication {
    static var callback: (() -> Void)?
    func subAppDidExit() {
        Self.callback?()
    }
}

extension LifecycleAndDependencyTests {
    @MainActor
    func testReentrantResetFromPriorPage() async {
        let m = ModoraManager(types: [ResetOnExit.self, Screen.self])
        Screen.trace = []
        m.open(m.modules[0])
        await m.waitUntilIdle()
        ResetOnExit.callback = {
            m.resetSession()
        }
        defer {
            ResetOnExit.callback = nil
        }
        m.open(m.modules[1])
        await m.waitUntilIdle()
        XCTAssertFalse(Screen.trace.contains("did"))
        XCTAssertNil(m.activeModuleID)
        XCTAssertFalse(m.canGoBack)
    }

    @MainActor
    func testUncommittedServiceIsNeverShared() async throws {
        let context = ApplicationContext()
        let a = ModoraManager(types: [Owner.self, Uncommitted.self], applicationContext: context)
        let b = ModoraManager(types: [Owner.self, Client.self], applicationContext: context)
        Uncommitted.pending = false
        a.start(Uncommitted.self)
        guard
            await reached({
                Uncommitted.pending
            })
        else {
            return
        }
        b.start(Client.self)
        await b.waitUntilIdle()
        Uncommitted.gate?.resume()
        Uncommitted.gate = nil
        await a.waitUntilIdle()
        XCTAssertTrue(a.instances.isEmpty && b.instances.isEmpty)
        guard case .serviceInitializing = b.lastError else {
            return XCTFail("未隔离提交前的共享服务")
        }
        b.start(Client.self)
        await b.waitUntilIdle()
        let client = try XCTUnwrap(b.instances[b.modules[1].id] as? Client)
        XCTAssertEqual(client.resource?.changed, false)
    }

    @MainActor
    func testNoReactivationUntilNewSession() async {
        let m = ModoraManager(types: [Warm.self, SessionWorker.self])
        Warm.events = []
        m.connect(SceneContext())
        // 这里覆盖已经完成首次预热的会话。未出队就注销由 SessionAndEventTests 独立验证。
        await m.waitUntilIdle()
        XCTAssertEqual(Warm.events, ["created"])
        m.resetSession()
        await m.waitUntilIdle()
        XCTAssertTrue(m.instances.isEmpty)
        m.startSession()
        m.startSession()
        await m.waitUntilIdle()
        XCTAssertEqual(m.instances.count, 2)
        XCTAssertEqual(Warm.events.last, "created")
        XCTAssertEqual(
            Warm.events.filter {
                $0 == "created"
            }.count,
            2
        )
    }

    @MainActor
    func testRetirementWaitsForUncooperativeHandlerAndRejectsLateCommands() async {
        let m = ModoraManager(types: [Stubborn.self, Screen.self])
        Stubborn.trace = []
        Stubborn.callback = {
            m.open(m.modules[1])
        }
        defer {
            Stubborn.callback = nil
        }
        var callbacks: [EventResult] = []
        m.send(.backgroundTask("pending")) {
            callbacks.append($0)
        }
        guard
            await reached({
                Stubborn.gate != nil
            })
        else {
            return
        }
        m.unload(m.modules[0])
        await m.waitUntilIdle()
        XCTAssertEqual(callbacks, [.cancelled])
        XCTAssertTrue(Stubborn.trace.isEmpty)
        XCTAssertTrue(m.instances.isEmpty)
        Stubborn.gate?.resume()
        Stubborn.gate = nil
        await m.waitForCleanup()
        await m.waitUntilIdle()
        XCTAssertEqual(Stubborn.trace, ["returned", "release", "destroy"])
        XCTAssertEqual(callbacks, [.cancelled])
        XCTAssertNil(m.activeModuleID)
    }

    @MainActor
    func testResponseCoalescingAcrossWindows() async {
        let context = ApplicationContext()
        let a = ModoraManager(types: [Notices.self], applicationContext: context)
        let b = ModoraManager(types: [Notices.self], applicationContext: context)
        Notices.count = 0
        let time = Date()
        var callbacks: [EventResult] = []
        for manager in [a, b] {
            manager.receiveNotificationResponse(
                requestID: "request",
                deliveredAt: time,
                action: "open",
                payload: [:]
            ) {
                callbacks.append($0)
            }
        }
        guard
            await reached({
                callbacks.count >= 2
            })
        else {
            return
        }
        XCTAssertEqual(callbacks, [.handled, .handled])
        XCTAssertEqual(Notices.count, 1)
        b.receiveNotificationResponse(
            requestID: "request",
            deliveredAt: time,
            action: "open",
            payload: [:]
        )
        b.receiveNotificationResponse(
            requestID: "request",
            deliveredAt: time,
            action: "dismiss",
            payload: [:]
        ) {
            callbacks.append($0)
        }
        guard
            await reached({
                callbacks.count >= 3
            })
        else {
            return
        }
        XCTAssertEqual(Notices.count, 2)
    }

    @MainActor
    func testDeadlineRunsFromSubmission() async {
        let manager = ModoraManager(types: [Fast.self])
        var results: [EventResult] = []
        manager.send(.shortcut("bounded", [:]), timeout: 0.001) {
            results.append($0)
        }
        // 当前执行器暂未让出，排队期间已经消耗完预算，不能再唤醒模块。
        let end = ProcessInfo.processInfo.systemUptime + 0.004
        while ProcessInfo.processInfo.systemUptime < end {}
        await manager.waitUntilIdle()
        XCTAssertEqual(results, [.timedOut])
        XCTAssertTrue(manager.instances.isEmpty)
    }
}

private final class ResetDuringWillExit: SubApplication {
    static var reset: (() -> Void)?
    static var announcements = 0
    func subAppWillExit() {
        Self.announcements += 1
        Self.reset?()
    }
}

extension LifecycleAndDependencyTests {
    @MainActor
    func testWillExitResetOnlyAnnouncedOnce() async {
        let m = ModoraManager(types: [ResetDuringWillExit.self, Screen.self])
        ResetDuringWillExit.announcements = 0
        ResetDuringWillExit.reset = {
            m.resetSession()
        }
        defer {
            ResetDuringWillExit.reset = nil
        }
        m.open(m.modules[0])
        m.open(m.modules[1])
        await m.waitUntilIdle()
        XCTAssertEqual(ResetDuringWillExit.announcements, 1)
        XCTAssertTrue(m.instances.isEmpty)
    }
}
