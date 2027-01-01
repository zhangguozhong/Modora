import Foundation
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

private struct Select: ResultRoute {
    typealias Result = Int
}
private struct MissingRoute: ModuleRoute {}
@RouteProvider
private enum Picker {
    @Route
    static func page(_ route: Select, router: ModuleRouter) -> ModuleRouter {
        router
    }
}

@MainActor
final class RequestTests: XCTestCase {
    func testNavigationReceiptAndStaleDismissal() async throws {
        let manager = ModoraManager(types: [Picker.self])
        let first = try await manager.openAndWait(Select())
        XCTAssertEqual(first, manager.presentationID)
        let next = try await manager.submit(Select()).value()
        manager.presentationDidDismiss(first)
        await manager.waitUntilIdle()
        XCTAssertEqual(next, manager.presentationID)
        manager.presentationDidDismiss(next)
        await manager.waitUntilIdle()
        XCTAssertNotEqual(next, manager.presentationID)
    }

    func testResultDoesNotBlockWindow() async throws {
        let manager = ModoraManager(types: [Picker.self])
        let task = Task { try await manager.openForResult(Select()) }
        for _ in 0..<1000 where manager.currentPage == nil { await Task.yield() }
        await manager.waitUntilIdle()
        let router = try XCTUnwrap(manager.currentPage as? ModuleRouter)
        XCTAssertTrue(router.finish(Select.self, returning: 42))
        XCTAssertFalse(router.finish(Select.self, returning: 99))
        let result = try await task.value
        XCTAssertEqual(result, 42)
    }

    func testRequestRejection() async throws {
        let manager = ModoraManager(types: [Picker.self])
        do {
            _ = try await manager.openAndWait(MissingRoute())
            XCTFail()
        } catch is ModoraError {}
        let request = manager.submit(Select())
        request.cancel()
        do {
            _ = try await request.value()
            XCTFail()
        } catch is CancellationError {}
        await manager.waitUntilIdle()
        XCTAssertNil(manager.presentationID)
    }
}

extension RequestTests {
    func testDeferredReplacementResumeAndTimeout() async throws {
        var config = ModoraConfiguration(navigation: .init(timing: .whenActive))
        config.timeout.navigationDeferral = 0.4
        let manager = ModoraManager(types: [Picker.self], configuration: config)
        manager.connect(SceneContext())
        manager.transition(to: .background)
        await manager.waitUntilIdle()
        let first = manager.submit(Select())
        let second = manager.submit(Select())
        await manager.waitUntilIdle()
        do {
            _ = try await first.value()
            XCTFail()
        } catch RequestFailure.replaced {}
        manager.transition(to: .foregroundActive)
        let token = try await second.value()
        XCTAssertEqual(manager.presentationID, token)
        manager.transition(to: .background)
        await manager.waitUntilIdle()
        do {
            _ = try await manager.openAndWait(Select())
            XCTFail()
        } catch RequestFailure.activationTimeout {}
        XCTAssertEqual(manager.diagnosticSnapshot().pendingCommands, 0)
    }

    func testTotalBudgetAndCapacity() async throws {
        var config = ModoraConfiguration()
        config.timeout.total = 0
        config.maximumPendingRequests = 1
        let manager = ModoraManager(types: [Picker.self], configuration: config)
        let first = manager.submit(Select())
        let second = manager.submit(Select())
        do {
            _ = try await second.value()
            XCTFail()
        } catch RequestFailure.capacity {}
        do {
            _ = try await first.value()
            XCTFail()
        } catch RequestFailure.totalTimeout {}
        XCTAssertNil(manager.presentationID)
        XCTAssertEqual(manager.diagnosticSnapshot().pendingCommands, 0)
    }

    func testResultsIsolatedAcrossWindowsAndInvalidation() async throws {
        for mode in 0..<5 {
            let left = ModoraManager(types: [Picker.self])
            let right = ModoraManager(types: [Picker.self])
            left.connect(SceneContext())
            // 创建请求前保存基线；断言按窗口隔离，不能用全局归零代替。
            let baseline = left.diagnosticSnapshot()
            let a = Task { try await left.openForResult(Select()) }
            let b = Task { try await right.openForResult(Select()) }
            for _ in 0..<1000 where left.currentPage == nil || right.currentPage == nil {
                await Task.yield()
            }
            let old = try XCTUnwrap(left.currentPage as? ModuleRouter)
            let active = try XCTUnwrap(right.currentPage as? ModuleRouter)
            switch mode {
            case 0: left.resetSession()
            case 1: left.unload(try XCTUnwrap(left.descriptor(for: Picker.self)))
            case 2: left.disconnect()
            case 3: a.cancel()
            default: left.open(Select())
            }
            await left.waitUntilIdle()
            do {
                _ = try await a.value
                XCTFail()
            } catch is CancellationError {}
            XCTAssertFalse(old.finish(Select.self, returning: -1))
            await left.waitUntilIdle()
            let after = left.diagnosticSnapshot()
            XCTAssertEqual(after.pendingResultCount, baseline.pendingResultCount)
            XCTAssertEqual(after.subscriptionCount, baseline.subscriptionCount)
            XCTAssertEqual(right.diagnosticSnapshot().pendingResultCount, 1)
            XCTAssertTrue(active.finish(Select.self, returning: mode))
            let result = try await b.value
            XCTAssertEqual(result, mode)
            XCTAssertFalse(active.finish(Select.self, returning: mode))
            XCTAssertEqual(right.diagnosticSnapshot().pendingResultCount, 0)
        }
    }
}

extension RequestTests {
    func testRequestTimingsCorrelateWithTransaction() async throws {
        let manager = ModoraManager(types: [Picker.self])
        var event: RequestEvent?
        var operation: UUID?
        manager.onRequestEvent = { event = $0 }
        manager.onDiagnosticEvent = { operation = $0.operationID }
        _ = try await manager.openAndWait(Select())
        for _ in 0..<100 where event == nil { await Task.yield() }
        let value = try XCTUnwrap(event)
        XCTAssertTrue(value.succeeded)
        XCTAssertEqual(value.operationID, operation)
        XCTAssertGreaterThanOrEqual(value.elapsed, value.timings.construction)
        XCTAssertEqual(value.timings.rollback, 0)
    }
}

private struct UnknownAction: ActionRoute {}

extension RequestTests {
    func testMissingActionReportsFailedRequest() async throws {
        let manager = ModoraManager(types: [Picker.self])
        var event: RequestEvent?
        manager.onRequestEvent = { event = $0 }
        do {
            try await manager.perform(UnknownAction())
            XCTFail()
        } catch is ModoraError {}
        await manager.waitUntilIdle()
        for _ in 0..<100 where event == nil { await Task.yield() }
        XCTAssertFalse(try XCTUnwrap(event).succeeded)
    }
}
