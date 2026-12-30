import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

/// 同一窗口中，创建时派生的命令与外部命令可以指向同一个目标，必须按来源区分。
private final class Previous: SubApplication {
    func home(_ router: ModuleRouter) -> String {
        "previous"
    }
}
private final class Next: SubApplication {
    func home(_ router: ModuleRouter) -> String {
        "next"
    }
}
private final class Queued: BizModule {}
private final class Blocked: BizModule {
    static var provides: [Any.Type] {
        [Blocked.self]
    }
    static var gate: CheckedContinuation<Void, Never>?
    static var attempts = 0
    static var creations = 0
    static var fail = false
    func prepare() async throws {
        Self.attempts += 1
        if Self.attempts == 1 {
            await withCheckedContinuation {
                Self.gate = $0
            }
        }
        if Self.fail {
            throw CancellationError()
        }
    }
    func moduleDidCreate() {
        Self.creations += 1
    }
}
private struct NeedsService: ServiceInjectable {
    func modoraInject(_ context: InjectionContext) throws {
        _ = try context.resolve(Blocked.self)
    }
}
private final class Origin: SubApplication {
    static weak var manager: ModoraManager?
    static var results: [EventResult] = []
    func moduleDidCreate() {
        guard let m = Self.manager, let next = m.descriptor(for: Next.self) else {
            return
        }
        m.send(.remoteNotification([:])) {
            Self.results.append($0)
        }
        m.start(Queued.self)
        m.open(next)
    }
    func home(_ router: ModuleRouter) -> NeedsService {
        NeedsService()
    }
}
private final class Dependency: BizModule {
    static var provides: [Any.Type] {
        [Dependency.self]
    }
    static var events: [String] = []
    static var callbackDuration: TimeInterval = 0
    func moduleDidCreate() {
        let start = DispatchTime.now().uptimeNanoseconds
        Self.events.append("create")
        Self.callbackDuration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
    }
    func synchronizeLifecycle(_ state: LifecycleSnapshot) {
        Self.events.append("sync")
    }
    func moduleWillDestroy() {
        Self.events.append("destroy")
    }
}
private final class Dependent: BizModule {
    func inject(_ context: InjectionContext) throws {
        _ = try context.resolve(Dependency.self)
    }
    func prepare() async throws {
        Dependency.events.append("prepare")
    }
    func moduleWillDestroy() {
        Dependency.events.append("stop")
    }
}

@MainActor
private final class Holder: ServiceInjectable {
    @LazyInjected(Blocked.self)
    var deferred
    // 旧式预建对象显式绑定测试。普通路由对象由构造事务直接注入。
    func modoraInject(_ context: InjectionContext) throws {
        try _deferred.bind(to: context)
    }
}
private final class Receiver: BizModule, RemoteNotificationHandling {
    static weak var holder: Holder?
    static func accepts(_ event: SystemEvent) -> Bool {
        true
    }
    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        _ = try await Self.holder?.deferred.value
        return .handled
    }
}

private final class Token {}
private final class Background: BizModule {
    static weak var local: ModoraManager?
    static weak var other: ModoraManager?
    static var job: Task<Bool, Never>?
    static var resume = false
    func prepare() async throws {
        guard let local = Self.local, let other = Self.other else {
            throw CancellationError()
        }
        do {
            _ = try await local.service(Token.self)
            XCTFail("同一窗口不能等待自己的队列")
        } catch ModoraError.serviceInitializing {}
        _ = try await other.service(Token.self)
        Self.job = Task { @MainActor in
            while !Self.resume {
                await Task.yield()
            }
            return (try? await local.service(Token.self)) != nil
        }
    }
}
@MainActor
final class OperationIsolationTests: XCTestCase {
    private func begin(_ fail: Bool) {
        Origin.results = []
        Blocked.gate = nil
        Blocked.attempts = 0
        Blocked.creations = 0
        Blocked.fail = fail
    }
    private func gate() async throws -> CheckedContinuation<Void, Never> {
        let stop = ProcessInfo.processInfo.systemUptime + 3
        while Blocked.gate == nil && ProcessInfo.processInfo.systemUptime < stop {
            await Task.yield()
        }
        let continuation = try XCTUnwrap(Blocked.gate)
        Blocked.gate = nil
        return continuation
    }
    func testRollbackDiscardsOnlyOriginatingCommands() async throws {
        for external in [false, true] {
            begin(true)
            let m = ModoraManager(types: [
                Previous.self, Next.self, Origin.self, Queued.self, Blocked.self
            ])
            Origin.manager = m
            m.open(try XCTUnwrap(m.descriptor(for: Previous.self)))
            await m.waitUntilIdle()
            m.open(try XCTUnwrap(m.descriptor(for: Origin.self)))
            let control = try await gate()
            if external {
                m.open(try XCTUnwrap(m.descriptor(for: Next.self)))
            }
            control.resume()
            await m.waitUntilIdle()
            XCTAssertEqual(m.currentPage as? String, external ? "next" : "previous")
            XCTAssertEqual(Origin.results, [.cancelled])
            XCTAssertNil(m.instances[ObjectIdentifier(Queued.self)])
            XCTAssertNil(m.instances[ObjectIdentifier(Origin.self)])
            if !external {
                XCTAssertNotNil(m.lastError)
            }
        }
    }
    func testCommittedCommandsRun() async throws {
        begin(false)
        let m = ModoraManager(types: [Next.self, Origin.self, Queued.self, Blocked.self])
        Origin.manager = m
        m.open(try XCTUnwrap(m.descriptor(for: Origin.self)))
        let control = try await gate()
        control.resume()
        await m.waitUntilIdle()
        XCTAssertEqual(Origin.results, [.unhandled])
        XCTAssertNotNil(m.instances[ObjectIdentifier(Queued.self)])
        XCTAssertEqual(m.currentPage as? String, "next")
    }
    func testDependencyCreationAndReverseDestruction() async throws {
        Dependency.events = []
        let m = ModoraManager(types: [Dependency.self, Dependent.self])
        m.start(Dependent.self)
        await m.waitUntilIdle()
        XCTAssertEqual(Dependency.events, ["create", "sync", "prepare"])
        let measured = try XCTUnwrap(m.startupDurations[ObjectIdentifier(Dependency.self)])
        let metrics = try XCTUnwrap(m.startupMetrics[ObjectIdentifier(Dependency.self)])
        XCTAssertEqual(measured, metrics.totalDuration)
        XCTAssertGreaterThanOrEqual(metrics.creationDuration, Dependency.callbackDuration)
        XCTAssertEqual(
            measured,
            metrics.preparationDuration + metrics.creationDuration + metrics.lifecycleDuration,
            accuracy: 1e-9
        )
        m.resetSession()
        await m.waitUntilIdle()
        XCTAssertEqual(Dependency.events.suffix(2), ["stop", "destroy"])
    }
    func testCancellationBeforeLazyPublicationAndRetry() async throws {
        begin(false)
        let m = ModoraManager(types: [Blocked.self, Receiver.self])
        let bound = try await m.bind(Holder())
        Receiver.holder = bound.value
        var results: [EventResult] = []
        let id = m.send(.remoteNotification([:])) {
            results.append($0)
        }
        let control = try await gate()
        m.cancelEvent(id)
        control.resume()
        await m.waitUntilIdle()
        XCTAssertEqual(results, [.cancelled])
        XCTAssertEqual(Blocked.creations, 0)
        XCTAssertNil(m.instances[ObjectIdentifier(Blocked.self)])
        _ = try await bound.value.deferred.value
        XCTAssertEqual(Blocked.attempts, 2)
        XCTAssertEqual(Blocked.creations, 1)
    }
    func testCancellingFirstWaiterPreservesSecond() async throws {
        begin(false)
        let m = ModoraManager(types: [Blocked.self])
        let bound = try await m.bind(Holder())
        let first = Task { @MainActor in
            try await bound.value.deferred.value
        }
        let control = try await gate()
        // 第二个任务在主执行器中先登记等待再挂起。
        let second = Task { @MainActor in
            try await bound.value.deferred.value
        }
        await Task { @MainActor in
        }.value
        first.cancel()
        control.resume()
        do {
            _ = try await first.value
            XCTFail()
        } catch is CancellationError {}
        _ = try await second.value
        XCTAssertEqual(Blocked.attempts, 1)
        XCTAssertEqual(Blocked.creations, 1)
    }
    func testPreparationOnlyBlocksCurrentWindowUntilReturn() async throws {
        let factory = ServiceFactory(Token.self, scope: .session) {
            Token()
        }
        let m = ModoraManager(types: [Background.self], services: [factory])
        let other = ModoraManager(types: [], services: [factory])
        Background.local = m
        Background.other = other
        Background.resume = false
        m.start(Background.self)
        await m.waitUntilIdle()
        Background.resume = true
        let task = try XCTUnwrap(Background.job)
        let success = await task.value
        XCTAssertTrue(success)
        Background.job = nil
    }
}

/// A 的 prepare 请求 B 的模块服务，B 再等待 A 将形成跨窗口环。第二次等待必须同步失败。
private final class FirstWindow: BizModule {
    static weak var next: ModoraManager?
    func prepare() async throws {
        _ = try await Self.next?.service(SecondWindow.self)
    }
}
private final class SecondWindow: BizModule {
    static weak var previous: ModoraManager?
    static var provides: [Any.Type] {
        [SecondWindow.self]
    }
    static var detected = false
    func prepare() async throws {
        do {
            _ = try await Self.previous?.service(Token.self)
        } catch ModoraError.serviceInitializing {
            Self.detected = true
        }
    }
}

extension OperationIsolationTests {
    func testRejectsCrossWindowWaitCycle() async {
        let a = ModoraManager(types: [FirstWindow.self])
        let b = ModoraManager(types: [SecondWindow.self])
        FirstWindow.next = b
        SecondWindow.previous = a
        SecondWindow.detected = false
        a.start(FirstWindow.self)
        await a.waitUntilIdle()
        XCTAssertTrue(SecondWindow.detected)
        XCTAssertNil(a.lastError)
    }
}
