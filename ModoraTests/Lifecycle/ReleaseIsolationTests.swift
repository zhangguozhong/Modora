import ModoraModule
import XCTest

/// 回调由测试显式恢复，模拟不支持 Swift 取消的第三方库。看门狗只负责让回归失败可退出。
@MainActor
private enum Barrier {
    static var waits: [CheckedContinuation<Void, Never>] = []
    static var onStart: (() -> Void)?
    static var destroyed = 0
    static func hold() async {
        await withCheckedContinuation { continuation in
            waits.append(continuation)
            onStart?()
        }
    }
    static func release() {
        let pending = waits
        waits.removeAll()
        for item in pending {
            item.resume()
        }
    }
}

private final class Blocked: SubApplication {
    func prepare() async throws {
        await Barrier.hold()
    }
    func moduleWillDestroy() {
        Barrier.destroyed += 1
    }
}
private final class Ready: SubApplication {}
private final class NeverReturns: SubApplication, SubApplicationEntryValidating {
    func validateEntry() async throws {
        await Barrier.hold()
    }
}
private final class Forward: SubApplication, SubApplicationEntryValidating {
    static var submit: (() -> Void)?
    func validateEntry() async throws {
        Self.submit?()
        try await Task.sleep(nanoseconds: 2_000_000_000)
    }
}

@MainActor
final class ReleaseIsolationTests: XCTestCase {
    func testRepeatedTimeoutHasBoundedRetirement() async {
        let manager = ModoraManager(
            types: [NeverReturns.self, Ready.self],
            configuration: .init(timeout: .init(entryValidation: 0.03))
        )
        for _ in 0..<12 {
            manager.open(manager.modules[0])
            await manager.waitUntilIdle()
        }
        manager.open(manager.modules[1])
        await manager.waitUntilIdle()
        XCTAssertEqual(Barrier.waits.count, 1)
        XCTAssertEqual(manager.activeModuleID, manager.modules[1].id)
        Barrier.release()
        await manager.waitForCleanup()
    }

    func testQueuedCrossWindowRequestCannotOutliveRollback() async {
        let target = ModoraManager(types: [Blocked.self, Ready.self])
        let caller = ModoraManager(
            types: [Forward.self],
            configuration: .init(timeout: .init(entryValidation: 0.04))
        )
        let started = expectation(description: "目标暂停")
        Barrier.onStart = {
            started.fulfill()
        }
        target.open(target.modules[0])
        await fulfillment(of: [started], timeout: 2)
        Barrier.onStart = nil
        Forward.submit = {
            target.open(target.modules[1])
        }
        caller.open(caller.modules[0])
        await caller.waitForCleanup()
        Forward.submit = nil
        Barrier.release()
        await target.waitForCleanup()
        XCTAssertEqual(target.activeModuleID, target.modules[0].id)
    }
}

extension ReleaseIsolationTests {
    /// 两个预算取早者。即便业务不返回，队列可继续展示无关页面，销毁仍等真实退出。
    func testPrepareAndTotalDeadlinesReleaseQueue() async {
        for total in [false, true] {
            var configuration = ModoraConfiguration()
            configuration.timeout.modulePreparation = total ? nil : 0.04
            configuration.timeout.operation = total ? 0.04 : nil
            let manager = ModoraManager(
                types: [Blocked.self, Ready.self],
                configuration: configuration
            )
            let watchdog = watchdogTask()
            let prior = Barrier.destroyed
            var timeouts = 0
            manager.onDiagnosticEvent = { event in
                if event.cancellationReason == .timeout {
                    timeouts += 1
                }
            }
            manager.open(manager.modules[0])
            manager.open(manager.modules[1])
            await manager.waitUntilIdle()
            XCTAssertEqual(timeouts, 1)
            XCTAssertEqual(manager.activeModuleID, manager.modules[1].id)
            XCTAssertEqual(manager.diagnosticSnapshot().drainingTasks.count, 1)
            XCTAssertEqual(Barrier.destroyed, prior)
            Barrier.release()
            await manager.waitForCleanup()
            watchdog.cancel()
            XCTAssertEqual(Barrier.destroyed, prior + 1)
            XCTAssertTrue(manager.diagnosticSnapshot().drainingTasks.isEmpty)
        }
    }

    private func watchdogTask() -> Task<Void, Never> {
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
                return
            }
            Barrier.release()
        }
    }

    /// 已经开始准备的跨窗口请求也应随来源取消。显式独立请求只服从目标窗口。
    func testCrossWindowInFlightAndIndependentSubmission() async {
        let target = ModoraManager(types: [Blocked.self, Ready.self])
        let caller = ModoraManager(
            types: [Forward.self],
            configuration: .init(timeout: .init(entryValidation: 0.06))
        )
        let watchdog = watchdogTask()
        Forward.submit = {
            target.open(target.modules[0])
            target.submitIndependently {
                target.open(target.modules[1])
            }
        }
        caller.open(caller.modules[0])
        await caller.waitForCleanup()
        Forward.submit = nil
        await target.waitUntilIdle()
        XCTAssertEqual(target.activeModuleID, target.modules[1].id)
        XCTAssertEqual(Barrier.waits.count, 1)
        Barrier.release()
        await target.waitForCleanup()
        watchdog.cancel()
    }

    func testWindowCapacityAndConfigWriteback() async {
        var configuration = ModoraConfiguration(timeout: .init(entryValidation: 0.03))
        configuration.taskLimits.perWindow = 1
        configuration.timeout.systemEvent = 1
        configuration.navigation.maximumHistoryCount = 4
        configuration.diagnostics.isEnabled = false
        XCTAssertEqual(configuration.timeout.systemEvent, 1)
        XCTAssertEqual(configuration.navigation.maximumHistoryCount, 4)
        XCTAssertFalse(configuration.diagnostics.isEnabled)
        XCTAssertEqual(configuration.timeout.entryValidation, 0.03)
        let manager = ModoraManager(
            types: [NeverReturns.self, Ready.self],
            configuration: configuration
        )
        var rejected = 0
        manager.onDiagnosticEvent = { event in
            if event.cancellationReason == .capacity {
                rejected += 1
            }
        }
        manager.open(manager.modules[0])
        manager.open(manager.modules[1])
        await manager.waitUntilIdle()
        XCTAssertEqual(rejected, 1)
        Barrier.release()
        await manager.waitForCleanup()
        manager.open(manager.modules[1])
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.activeModuleID, manager.modules[1].id)
    }
}

private final class Origin: SubApplication {
    static var submit: (() -> Void)?
    func prepare() async throws {
        Self.submit?()
    }
}

extension ReleaseIsolationTests {
    /// 当来源已提交，等待中的目标仍需响应来源会话重置和实例卸载。
    func testCommittedSourceRetirementStopsUncommittedWork() async {
        for reset in [true, false] {
            let target = ModoraManager(types: [Blocked.self, Ready.self])
            let source = ModoraManager(types: [Origin.self])
            let started = expectation(description: "目标准备已启动")
            let watchdog = watchdogTask()
            Barrier.onStart = {
                started.fulfill()
            }
            Origin.submit = {
                target.open(target.modules[0])
            }
            source.open(source.modules[0])
            await source.waitUntilIdle()
            await fulfillment(of: [started], timeout: 2)
            Origin.submit = nil
            Barrier.onStart = nil
            if reset {
                source.resetSession()
            } else {
                source.unload(source.modules[0])
            }
            await source.waitUntilIdle()
            await target.waitUntilIdle()
            XCTAssertNil(target.activeModuleID)
            XCTAssertEqual(Barrier.waits.count, 1)
            Barrier.release()
            await target.waitForCleanup()
            watchdog.cancel()
        }
    }

    /// 挂起的展示请求不能在场景重新激活时丢失来源，已经提交的页面也不能被补偿。
    func testDeferredAndCommittedNavigationHaveDifferentBoundaries() async {
        for active in [true, false] {
            let target = ModoraManager(
                types: [Ready.self],
                configuration: .init(navigation: .init(timing: .whenActive))
            )
            target.connect(SceneContext())
            target.transition(to: active ? .foregroundActive : .background)
            await target.waitUntilIdle()
            let source = ModoraManager(
                types: [Forward.self],
                configuration: .init(timeout: .init(entryValidation: 0.1))
            )
            Forward.submit = {
                target.open(target.modules[0])
            }
            source.open(source.modules[0])
            await source.waitForCleanup()
            Forward.submit = nil
            target.transition(to: .foregroundActive)
            await target.waitUntilIdle()
            XCTAssertEqual(target.activeModuleID != nil, active)
        }
    }
}
