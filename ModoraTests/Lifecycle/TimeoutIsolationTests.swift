import ModoraService
import ModoraModule
import XCTest

/// 用可控的回调模拟不理会 Task.cancel 的第三方 SDK。看门狗仅在旧实现阻塞时解锁测试。
@MainActor
private final class Hold {
    var continuation: CheckedContinuation<Void, Never>?
    var started: (() -> Void)?
    var completed = false
    var destroyed = 0
    var onDestroyed: (() -> Void)?
    var afterResume: (() -> Void)?
    func suspend() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            started?()
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.resume()
            }
        }
        completed = true
        afterResume?()
    }
    func resume() {
        let pending = continuation
        continuation = nil
        pending?.resume()
    }
}
private final class Home: SubApplication {}
private final class Other: SubApplication {}
private final class Suspended: SubApplication, SubApplicationEntryValidating {
    static var next: Hold?
    let gate = next
    func validateEntry() async throws {
        await (gate ?? Self.next)?.suspend()
    }
    func moduleWillDestroy() {
        gate?.destroyed += 1
    }
}

@MainActor
final class TimeoutIsolationTests: XCTestCase {
    func testLateResetCannotChangeEitherWindowAndQueueContinues() async {
        let hold = Hold()
        Suspended.next = hold
        defer {
            Suspended.next = nil
        }
        let manager = ModoraManager(
            types: [Home.self, Suspended.self, Other.self],
            configuration: .init(timeout: .init(entryValidation: 0.05))
        )
        let second = ModoraManager(types: [Home.self])
        manager.open(manager.modules[0])
        second.open(second.modules[0])
        await manager.waitUntilIdle()
        await second.waitUntilIdle()
        let prior = manager.presentationID
        let untouched = second.presentationID
        hold.afterResume = { [weak manager, weak second] in
            manager?.resetSession()
            second?.resetSession()
        }
        manager.open(manager.modules[1])
        await manager.waitUntilIdle()
        XCTAssertFalse(hold.completed)
        XCTAssertEqual(manager.presentationID, prior)
        XCTAssertEqual(hold.destroyed, 0)
        manager.open(manager.modules[2])
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.activeModuleID, manager.modules[2].id)
        hold.resume()
        await manager.waitForCleanup()
        await second.waitUntilIdle()
        XCTAssertTrue(hold.completed)
        XCTAssertEqual(hold.destroyed, 1)
        XCTAssertEqual(manager.activeModuleID, manager.modules[2].id)
        XCTAssertEqual(second.presentationID, untouched)
    }
}

private enum Denial: Error {
    case permission
}
private final class Rejected: SubApplication, SubApplicationEntryValidating {
    func validateEntry() async throws {
        throw Denial.permission
    }
}
private final class Aborted: SubApplication, SubApplicationEntryValidating {
    func validateEntry() async throws {
        throw CancellationError()
    }
}
private final class Preparing: SubApplication {
    static var next: Hold?
    let hold = next
    func prepare() async throws {
        await hold?.suspend()
    }
    func moduleWillDestroy() {
        hold?.destroyed += 1
        hold?.onDestroyed?()
    }
}

extension TimeoutIsolationTests {
    /// 已发布的实例不能同时执行两次进入校验。旧任务结束后原实例应能再次进入。
    func testCachedInstanceCannotReenterUntilCleanup() async {
        let manager = ModoraManager(
            types: [Suspended.self, Home.self],
            configuration: .init(timeout: .init(entryValidation: 0.05))
        )
        manager.open(manager.modules[0])
        await manager.waitUntilIdle()
        manager.open(manager.modules[1])
        await manager.waitUntilIdle()
        let gate = Hold()
        Suspended.next = gate
        defer {
            Suspended.next = nil
        }
        var reasons = [String]()
        manager.onEntryValidationFailure = { _, reason in
            switch reason {
            case .timedOut: reasons.append("timeout")
            case .busy: reasons.append("busy")
            default: XCTFail()
            }
        }
        for _ in 0..<2 {
            manager.open(manager.modules[0])
            await manager.waitUntilIdle()
        }
        XCTAssertEqual(reasons, ["timeout", "busy"])
        XCTAssertEqual(manager.activeModuleID, manager.modules[1].id)
        gate.resume()
        await manager.waitForCleanup()
        Suspended.next = nil
        manager.open(manager.modules[0])
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.activeModuleID, manager.modules[0].id)
    }

    func testDiagnosticDeliveredOnceAfterRollback() async {
        let manager = ModoraManager(types: [Rejected.self, Aborted.self])
        var results = [ObjectIdentifier]()
        manager.onEntryValidationFailure = { [weak manager] item, reason in
            XCTAssertNil(manager?.instances[item.id])
            switch reason {
            case .rejected(let cause): XCTAssertTrue(cause is Denial)
            case .cancelled: XCTAssertTrue(item.type == Aborted.self)
            default: XCTFail()
            }
            results.append(item.id)
        }
        for module in manager.modules {
            manager.open(module)
            await manager.waitUntilIdle()
        }
        XCTAssertEqual(results, manager.modules.map(\.id))
    }

    /// 反复重置并重建同类型实例。旧 prepare 可以迟到，但不能操作新会话或提前释放资源。
    func testCancelledPreparationDoesNotPinQueueOrLeak() async {
        let manager = ModoraManager(types: [Preparing.self, Home.self])
        for _ in 0..<40 {
            let gate = Hold()
            Preparing.next = gate
            gate.started = { [weak manager] in
                manager?.resetSession()
            }
            gate.afterResume = { [weak manager] in
                manager?.resetSession()
            }
            manager.open(manager.modules[0])
            await manager.waitUntilIdle()
            Preparing.next = nil
            XCTAssertFalse(gate.completed)
            XCTAssertEqual(gate.destroyed, 0)
            manager.open(manager.modules[1])
            await manager.waitUntilIdle()
            gate.resume()
            await manager.waitForCleanup()
            XCTAssertTrue(gate.completed)
            XCTAssertEqual(gate.destroyed, 1)
            XCTAssertEqual(manager.activeModuleID, manager.modules[1].id)
        }
    }
}

extension TimeoutIsolationTests {
    /// 清理池可以延长旧模块的寿命，但不能反向保留整个窗口。
    func testDrainingTaskDoesNotKeepWindowAlive() async {
        let gate = Hold()
        Preparing.next = gate
        defer {
            Preparing.next = nil
        }
        weak var window: ModoraManager?
        do {
            let manager = ModoraManager(types: [Preparing.self])
            window = manager
            gate.started = { [weak manager] in
                manager?.resetSession()
            }
            manager.open(manager.modules[0])
            await manager.waitUntilIdle()
        }
        XCTAssertNil(window)
        XCTAssertFalse(gate.completed)
        let done = expectation(description: "销毁已退出的候选实例")
        gate.onDestroyed = {
            done.fulfill()
        }
        gate.resume()
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(gate.destroyed, 1)
    }

    /// 主执行器忙时定时器可能晚于校验返回，写入路径仍应独立判断截止时间。
    func testExpiredPermissionBeforeTimerCanRun() async {
        let gate = Hold()
        Suspended.next = gate
        defer {
            Suspended.next = nil
        }
        let manager = ModoraManager(
            types: [Home.self, Suspended.self],
            configuration: .init(timeout: .init(entryValidation: 0.03))
        )
        manager.open(manager.modules[0])
        await manager.waitUntilIdle()
        let original = manager.presentationID
        gate.started = { [weak manager, weak gate] in
            Thread.sleep(forTimeInterval: 0.05)
            manager?.resetSession()
            gate?.resume()
        }
        var timeoutCount = 0
        manager.onEntryValidationFailure = { _, reason in
            if case .timedOut = reason {
                timeoutCount += 1
            }
        }
        manager.open(manager.modules[1])
        await manager.waitForCleanup()
        XCTAssertEqual(timeoutCount, 1)
        XCTAssertEqual(manager.presentationID, original)
    }
}

extension TimeoutIsolationTests {
    func testQueueBudgetDoesNotWaitForHead() async throws {
        let hold = Hold()
        Suspended.next = hold
        defer {
            hold.resume()
            Suspended.next = nil
        }
        var configuration = ModoraConfiguration()
        configuration.timeout.queueWait = 0.08
        let manager = ModoraManager(
            types: [Suspended.self],
            services: [
                ServiceFactory(Int.self, scope: .session, make: { 1 })
            ],
            configuration: configuration
        )
        manager.open(manager.modules[0])
        while hold.continuation == nil && !hold.completed { await Task.yield() }
        do {
            _ = try await manager.service(Int.self)
            XCTFail()
        } catch RequestFailure.queueTimeout {}
        XCTAssertFalse(hold.completed)
        XCTAssertEqual(manager.diagnosticSnapshot().pendingCommands, 0)
        hold.resume()
        await manager.waitUntilIdle()
    }
}
