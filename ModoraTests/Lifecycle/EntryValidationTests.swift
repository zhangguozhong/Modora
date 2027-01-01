import Combine
import ModoraModule
import ModoraService
import ModoraRouter
import XCTest

@MainActor
private enum Transition {
    static var trace: [String] = []
    static var action: ((String) -> Void)?
    static func record(_ name: String) {
        trace.append(name)
        action?(name)
    }
}
private final class FirstScreen: SubApplication {
    func subAppWillExit() {
        Transition.record("A-")
    }
    func subAppDidExit() {
        Transition.record("A--")
    }
    func subAppWillEnter() {
        Transition.record("A+")
    }
    func subAppDidEnter() {
        Transition.record("A++")
    }
}
private final class SecondScreen: SubApplication {
    func subAppWillEnter() {
        Transition.record("B+")
    }
    func subAppDidEnter() {
        Transition.record("B++")
    }
    func subAppWillExit() {
        Transition.record("B-")
    }
    func subAppDidExit() {
        Transition.record("B--")
    }
}
@MainActor
final class EntryValidationTests: XCTestCase {
    func testLegacyOrderAndReentrantNavigation() async {
        let manager = ModoraManager(types: [FirstScreen.self, SecondScreen.self])
        manager.open(manager.modules[0])
        await manager.waitUntilIdle()
        Transition.trace = []
        Transition.action = { event in
            if event == "A-" {
                manager.goBack()
            }
        }
        defer {
            Transition.action = nil
        }
        manager.open(manager.modules[1])
        await manager.waitUntilIdle()
        XCTAssertEqual(Transition.trace, ["A-", "B+", "A--", "B++", "B-", "A+", "B--", "A++"])
    }
}

/// 每个测试窗口各有自己的控制对象，允许两个相同子应用在不同窗口做出不同决定。
@MainActor
private final class Gate {
    enum Denied: Error {
        case rejected
    }
    var check: () async throws -> Void = {}
    var validations = 0
    var releases = 0
    var enters = 0
    weak var page: CandidatePage?
    weak var instance: GuardedScreen?
    func window(timeout: Double? = nil) -> ModoraManager {
        ModoraManager(
            types: [FirstScreen.self, GuardedScreen.self, SecondScreen.self],
            services: [
                ServiceFactory(Gate.self, scope: .scene) {
                    self
                }
            ],
            configuration: .init(timeout: .init(entryValidation: timeout))
        )
    }
}

private final class CandidatePage {}
private final class GuardedScreen: SubApplication, SubApplicationEntryValidating {
    private var gate: Gate?
    static var retentionPolicy: ModuleRetentionPolicy {
        .permanent
    }
    func inject(_ context: InjectionContext) throws {
        let gate = try context.resolve(Gate.self)
        self.gate = gate
        gate.instance = self
        try context.onRelease {
            gate.releases += 1
        }
    }
    func home(_ router: ModuleRouter) -> CandidatePage {
        let page = CandidatePage()
        gate?.page = page
        return page
    }
    func validateEntry() async throws {
        let gate = try XCTUnwrap(gate)
        XCTAssertNotNil(gate.page)
        gate.validations += 1
        try await gate.check()
    }
    func subAppDidEnter() {
        gate?.enters += 1
    }
}

extension EntryValidationTests {
    func testRejectionReleasesCandidateAndRevokesDerivedCommands() async {
        let gate = Gate()
        let manager = gate.window()
        manager.open(manager.modules[0])
        await manager.waitUntilIdle()
        let token = manager.presentationID
        Transition.trace = []
        gate.check = { [weak manager] in
            guard let manager else {
                return
            }
            manager.open(manager.modules[2])
            throw Gate.Denied.rejected
        }
        manager.open(manager.modules[1])
        await manager.waitUntilIdle()
        XCTAssertEqual(token, manager.presentationID)
        XCTAssertFalse(manager.canGoBack)
        XCTAssertTrue(Transition.trace.isEmpty)
        XCTAssertNil(gate.page)
        XCTAssertNil(gate.instance)
        XCTAssertEqual(gate.releases, 1)
        XCTAssertEqual(gate.enters, 0)
        guard case .navigationRejected? = manager.lastError else {
            return XCTFail("应当报告校验拒绝")
        }
    }

    func testSameApplicationSkipsValidationAndBackIsRetryable() async {
        let gate = Gate()
        let manager = gate.window()
        let target = manager.modules[1]
        manager.open(target)
        await manager.waitUntilIdle()
        manager.open(target)
        await manager.waitUntilIdle()
        XCTAssertEqual(gate.validations, 1)
        manager.open(manager.modules[0])
        await manager.waitUntilIdle()
        let old = manager.presentationID
        let cached = gate.instance
        gate.check = {
            throw Gate.Denied.rejected
        }
        manager.goBack()
        await manager.waitUntilIdle()
        XCTAssertEqual(old, manager.presentationID)
        XCTAssertTrue(manager.canGoBack)
        XCTAssertTrue(cached === gate.instance)
        XCTAssertEqual(gate.releases, 0)
        gate.check = {}
        manager.goBack()
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.activeModuleID, target.id)
        XCTAssertEqual(gate.validations, 3)
        XCTAssertEqual(gate.enters, 2)
    }

    func testReentrantUnloadAfterCommitAndResetAtEachWillCallback() async {
        for event in ["A-", "B+"] {
            for reset in [false, true] {
                let manager = ModoraManager(types: [FirstScreen.self, SecondScreen.self])
                manager.open(manager.modules[0])
                await manager.waitUntilIdle()
                Transition.trace = []
                Transition.action = { name in
                    guard name == event else {
                        return
                    }
                    if reset {
                        manager.resetSession()
                    } else {
                        manager.unload(manager.modules[1])
                    }
                }
                defer {
                    Transition.action = nil
                }
                manager.open(manager.modules[1])
                await manager.waitUntilIdle()
                if reset {
                    XCTAssertEqual(
                        Transition.trace,
                        event == "A-" ? ["A-", "A--"] : ["A-", "B+", "A--"]
                    )
                    XCTAssertTrue(manager.instances.isEmpty)
                } else {
                    XCTAssertEqual(Transition.trace, ["A-", "B+", "A--", "B++", "B-", "B--"])
                    XCTAssertTrue(manager.disabledModuleIDs.contains(manager.modules[1].id))
                }
                XCTAssertNil(manager.presentationID)
            }
        }
    }

    func testDeadlineRejectsLateSuccess() async {
        let gate = Gate()
        let manager = gate.window(timeout: 0.03)
        gate.check = {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            XCTAssertTrue(Task.isCancelled)
        }
        manager.open(manager.modules[1])
        await manager.waitUntilIdle()
        XCTAssertNil(manager.presentationID)
        await manager.waitForCleanup()
        XCTAssertEqual(gate.releases, 1)
        XCTAssertEqual(gate.enters, 0)
        XCTAssertNil(gate.page)
    }

    func testSameWindowWaitIsRejectedWithoutBlockingQueue() async {
        let gate = Gate()
        let manager = gate.window()
        gate.check = { [weak manager] in
            guard let manager else {
                return
            }
            await manager.waitUntilIdle()
            do {
                _ = try await manager.service(Gate.self)
                XCTFail("不应排入同一窗口的等待队列")
            } catch ModoraError.serviceInitializing {}
        }
        manager.open(manager.modules[1])
        await manager.waitUntilIdle()
        XCTAssertEqual(gate.enters, 1)
    }

    func testCancellationDoesNotAffectConcurrentWindow() async {
        for disconnect in [false, true] {
            let a = Gate(), b = Gate()
            let first = a.window(), second = b.window()
            first.connect(SceneContext())
            first.transition(to: .foregroundActive)
            await first.waitUntilIdle()
            let started = expectation(description: "进入异步校验")
            a.check = {
                started.fulfill()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                XCTAssertTrue(Task.isCancelled)
            }
            first.open(first.modules[1])
            await fulfillment(of: [started], timeout: 2)
            second.open(second.modules[1])
            await second.waitUntilIdle()
            if disconnect {
                first.disconnect()
            } else {
                first.unload(first.modules[1])
            }
            await first.waitUntilIdle()
            XCTAssertEqual(a.enters, 0)
            XCTAssertNil(first.presentationID)
            await first.waitForCleanup()
            XCTAssertNil(a.instance)
            XCTAssertNil(a.page)
            XCTAssertEqual(a.releases, 1)
            XCTAssertEqual(b.enters, 1)
            XCTAssertNotNil(second.presentationID)
            XCTAssertEqual(b.releases, 0)
        }
    }
}

private struct Replacement: ModuleRoute {
    let value: Int
    let cleanup: @MainActor () -> Void
}
@RouteProvider
private enum ReplacementRoutes {
    @Route
    static func build(_ request: Replacement, context: RouteContext) throws -> Int {
        try context.onRelease(request.cleanup)
        return request.value
    }
}

extension EntryValidationTests {
    /// 同一入口换页不会触发退出回调，旧页清理仍可能在发布新页面前使窗口失效。
    func testReleaseResetDoesNotPublishReplacement() async {
        let manager = ModoraManager(types: [ReplacementRoutes.self])
        var pages: [Int] = []
        var releases = 0
        let observation = manager.pageChanges.sink { value in
            if let number = value as? Int {
                pages.append(number)
            }
        }
        defer {
            observation.cancel()
        }
        manager.open(
            Replacement(value: 1) { [weak manager] in
                releases += 1
                manager?.resetSession()
            }
        )
        await manager.waitUntilIdle()
        manager.open(
            Replacement(value: 2) {
                releases += 1
            }
        )
        await manager.waitUntilIdle()
        XCTAssertEqual(pages, [1])
        XCTAssertEqual(releases, 2)
        XCTAssertNil(manager.presentationID)
    }
}
