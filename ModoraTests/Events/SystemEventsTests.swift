import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

private final class ProcessResource {}

private final class WindowResource {}

@MainActor
private final class Observer: SubApplication, ApplicationLifecycle, ProtectedDataHandling,
    MemoryPressureHandling,
    SignificantTimeChangeHandling
{
    var callbacks: [String] = []
    var snapshot: LifecycleSnapshot?
    var process: ProcessResource?
    var window: WindowResource?
    static var factories: [ServiceFactory] {
        [
            .init(ProcessResource.self, scope: .application) {
                ProcessResource()
            },
            .init(WindowResource.self, scope: .scene) {
                WindowResource()
            }
        ]
    }

    func inject(_ context: InjectionContext) throws {
        process = try context.resolve(ProcessResource.self)
        window = try context.resolve(WindowResource.self)
    }

    func synchronizeLifecycle(_ state: LifecycleSnapshot) {
        snapshot = state
    }

    func moduleDidCreate() {
        callbacks.append("create")
    }

    func moduleWillDestroy() {
        callbacks.append("destroy")
    }

    func subAppWillEnter() {
        callbacks.append("willEnter")
    }

    func subAppDidEnter() {
        callbacks.append("didEnter")
    }

    func subAppWillExit() {
        callbacks.append("willExit")
    }

    func subAppDidExit() {
        callbacks.append("didExit")
    }

    func sceneDidConnect(_ context: SceneContext) {
        callbacks.append("connect")
    }

    func sceneDidBecomeActive() {
        callbacks.append("active")
    }

    func sceneWillResignActive() {
        callbacks.append("inactive")
    }

    func sceneDidEnterBackground() {
        callbacks.append("background")
    }

    func sceneWillEnterForeground() {
        callbacks.append("foreground")
    }

    func sceneDidDisconnect() {
        callbacks.append("disconnect")
    }

    func applicationDidFinishLaunching() {
        callbacks.append("launch")
    }

    func applicationWillTerminate() {
        callbacks.append("terminate")
    }

    func protectedDataAvailabilityChanged(_ value: Bool) {
        callbacks.append("protected")
    }

    func didReceiveMemoryWarning() {
        callbacks.append("pressure")
    }

    func significantTimeDidChange() {
        callbacks.append("time")
    }
}

private final class Launch: BizModule, ApplicationLaunchRegistration {
    static var registrations = 0
    static func registerAtLaunch() {
        registrations += 1
    }
    static var launchPolicy: ModuleLaunchPolicy {
        .applicationLaunch
    }
}

private final class WindowStart: BizModule {
    static var launchPolicy: ModuleLaunchPolicy {
        .sceneConnection
    }
}

private final class FirstActive: BizModule {
    static var launchPolicy: ModuleLaunchPolicy {
        .firstActivation
    }
}

private final class Listener: BizModule, URLHandling, RemoteNotificationHandling {
    static func accepts(_ event: SystemEvent) -> Bool {
        if case let .url(url) = event {
            return url.scheme == "modora-test"
        }
        return true
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        if case .remoteNotification = event {
            return .newData
        }
        return .handled
    }
}

private final class Competitor: BizModule, URLHandling, RemoteNotificationHandling {
    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        .failed
    }
}

private final class LongJob: BizModule, BackgroundTaskHandling {
    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        try await Task.sleep(nanoseconds: 3_000_000_000)
        return .handled
    }
}

final class SystemEvents: XCTestCase {
    @MainActor
    func testIndependentWindowsAndFactorySharing() async throws {
        let context = ApplicationContext()
        let a = ModoraManager(types: [Observer.self], applicationContext: context)
        let b = ModoraManager(types: [Observer.self], applicationContext: context)
        let entry = a.modules[0]
        for manager in [a, b] {
            manager.connect(SceneContext())
            manager.transition(to: .foregroundActive)
            manager.open(entry)
            await manager.waitUntilIdle()
        }
        let first = try XCTUnwrap(a.instances[entry.id] as? Observer)
        let second = try XCTUnwrap(b.instances[entry.id] as? Observer)
        XCTAssertTrue(first.process === second.process)
        XCTAssertFalse(first.window === second.window)
        XCTAssertNotEqual(first.snapshot?.scene, second.snapshot?.scene)
        XCTAssertEqual(first.snapshot?.sceneState, .foregroundActive)
        a.transition(to: .background)
        a.transition(to: .background)
        a.disconnect()
        await a.waitUntilIdle()
        XCTAssertEqual(
            first.callbacks,
            [
                "create", "willEnter", "didEnter", "inactive", "background", "disconnect",
                "willExit", "didExit",
                "destroy"
            ]
        )
        XCTAssertEqual(second.callbacks, ["create", "willEnter", "didEnter"])
        XCTAssertTrue(a.instances.isEmpty)
        XCTAssertEqual(b.activeModuleID, entry.id)
        a.connect(SceneContext())
        a.open(entry)
        await a.waitUntilIdle()
        let replacement = try XCTUnwrap(a.instances[entry.id] as? Observer)
        XCTAssertTrue(replacement.process === second.process)
        XCTAssertFalse(replacement.window === first.window)
    }

    @MainActor
    func testApplicationAndSceneDeduplication() async throws {
        let context = ApplicationContext()
        let modora = ModoraManager(types: [Observer.self], applicationContext: context)
        modora.open(modora.modules[0])
        await modora.waitUntilIdle()
        let instance = try XCTUnwrap(modora.instances.values.first as? Observer)
        let scene = SceneContext()
        for _ in 0..<2 {
            context.didFinishLaunching(in: modora)
            context.protectedDataChanged(true)
            modora.connect(scene)
            modora.transition(to: .foregroundActive)
        }
        context.significantTimeDidChange()
        context.memoryWarning()
        modora.transition(to: .foregroundInactive)
        modora.transition(to: .background)
        modora.transition(to: .foregroundActive)
        await modora.waitUntilIdle()
        context.willTerminate()
        context.willTerminate()
        XCTAssertEqual(
            instance.callbacks,
            [
                "create", "willEnter", "didEnter", "launch", "protected", "connect", "foreground",
                "active", "time",
                "pressure", "inactive", "background", "foreground", "active", "terminate"
            ]
        )
    }

    @MainActor
    func testStartupPoliciesAndLazySnapshot() async throws {
        let context = ApplicationContext()
        let modora = ModoraManager(
            types: [Launch.self, WindowStart.self, FirstActive.self, Observer.self],
            applicationContext: context
        )
        let count = Launch.registrations
        context.registerLaunchTasks(in: modora)
        context.didFinishLaunching(in: modora)
        await modora.waitUntilIdle()
        XCTAssertEqual(Launch.registrations, count + 1)
        XCTAssertEqual(modora.instances.count, 1)
        modora.connect(SceneContext())
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.instances.count, 2)
        modora.transition(to: .foregroundActive)
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.instances.count, 3)
        XCTAssertNil(modora.activeModuleID)
        modora.open(modora.modules[3])
        await modora.waitUntilIdle()
        let screen = try XCTUnwrap(modora.instances[modora.modules[3].id] as? Observer)
        XCTAssertEqual(screen.snapshot?.hasLaunched, true)
        XCTAssertFalse(screen.callbacks.contains("launch"))
    }

    @MainActor
    func testTargetedWakeAndUnload() async throws {
        let modora = ModoraManager(types: [Listener.self, Observer.self])
        modora.connect(SceneContext())
        modora.transition(to: .background)
        modora.setPaused(true)
        let ignored = await result(modora, .url(URL(fileURLWithPath: "/")))
        XCTAssertEqual(ignored, .unhandled)
        XCTAssertTrue(modora.instances.isEmpty)
        let event = SystemEvent.url(try XCTUnwrap(URL(string: "modora-test://callback")))
        let handled = await result(modora, event)
        XCTAssertEqual(handled, .handled)
        XCTAssertEqual(modora.instances.count, 1)
        XCTAssertNil(modora.activeModuleID)
        modora.unload(modora.modules[0])
        await modora.waitUntilIdle()
        let disabled = await result(modora, event)
        XCTAssertEqual(disabled, .unhandled)
    }

    @MainActor
    func testConflictAndAggregation() async throws {
        let modora = ModoraManager(types: [Listener.self, Competitor.self])
        let url = try XCTUnwrap(URL(string: "modora-test://callback"))
        let conflict = await result(modora, .url(url))
        XCTAssertEqual(conflict, .ambiguous)
        XCTAssertTrue(modora.instances.isEmpty)
        let push = await result(modora, .remoteNotification([:]))
        XCTAssertEqual(push, .newData)
        XCTAssertEqual(modora.instances.count, 2)
    }

    @MainActor
    func testTimeoutAndCancellationAreExactlyOnce() async throws {
        let modora = ModoraManager(types: [LongJob.self])
        var output: [EventResult] = []
        let expired = expectation(description: "超时仅回调一次")
        let cancelled = expectation(description: "卸载仅回调一次")
        expired.assertForOverFulfill = true
        cancelled.assertForOverFulfill = true
        let id = modora.send(.backgroundTask("timeout"), timeout: 0.01) {
            output.append($0)
            expired.fulfill()
        }
        // 运行器繁忙时，固定休眠无法保证计时器先取得主执行器。等超时真正结算后，
        // 再重复取消并等待旧任务退出，避免占用下一次事件的模块任务配额。
        await fulfillment(of: [expired], timeout: 2)
        modora.cancelEvent(id)
        await modora.waitForCleanup()
        modora.send(.backgroundTask("unload")) {
            output.append($0)
            cancelled.fulfill()
        }
        await modora.waitUntilIdle()
        modora.unload(modora.modules[0])
        await fulfillment(of: [cancelled], timeout: 2)
        await modora.waitForCleanup()
        XCTAssertEqual(output, [.timedOut, .cancelled])
    }

    @MainActor
    private func result(_ manager: ModoraManager, _ event: SystemEvent) async -> EventResult {
        await withCheckedContinuation { continuation in
            manager.send(event, timeout: 1) {
                continuation.resume(returning: $0)
            }
        }
    }
}

private final class SlowStartup: BizModule, BackgroundTaskHandling {
    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }

    func prepare() async throws {
        try await Task.sleep(nanoseconds: 1_000_000_000)
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        .handled
    }
}

extension SystemEvents {
    @MainActor
    func testTimeoutIncludesPreparation() async {
        let modora = ModoraManager(types: [SlowStartup.self])
        let outcome: EventResult = await withCheckedContinuation { continuation in
            modora.send(.backgroundTask("slow"), timeout: 0.03) {
                continuation.resume(returning: $0)
            }
        }
        await modora.waitUntilIdle()
        XCTAssertEqual(outcome, .timedOut)
        XCTAssertTrue(modora.instances.isEmpty)
    }

    @MainActor
    func testImmediateDisconnectDoesNotResurrectPrewarmedModules() async {
        let modora = ModoraManager(types: [WindowStart.self, FirstActive.self, Observer.self])
        modora.connect(SceneContext())
        modora.transition(to: .foregroundActive)
        modora.disconnect()
        modora.open(modora.modules[2])
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.sceneActivationState, .unattached)
        XCTAssertTrue(modora.instances.isEmpty)
    }
}

@BizModule
private final class RegisteredListener: BizModule, ApplicationLaunchRegistration, ShortcutHandling {
    static var launches = 0
    static func registerAtLaunch() {
        launches += 1
    }

    static func accepts(_ event: SystemEvent) -> Bool {
        if case .shortcut("test.dynamic", _) = event {
            return true
        }
        return false
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        .handled
    }
}

extension SystemEvents {
    @MainActor
    func testMacroIndexesBothCapabilitiesWithoutCreatingUnrelatedModules() async {
        let context = ApplicationContext()
        let modora = ModoraManager(applicationContext: context)
        let before = RegisteredListener.launches
        context.registerLaunchTasks(in: modora)
        XCTAssertEqual(RegisteredListener.launches, before + 1)
        XCTAssertTrue(modora.instances.isEmpty)
        let outcome = await result(modora, .shortcut("test.dynamic", [:]))
        XCTAssertEqual(outcome, .handled)
        XCTAssertEqual(Array(modora.instances.keys), [ObjectIdentifier(RegisteredListener.self)])
    }
}
