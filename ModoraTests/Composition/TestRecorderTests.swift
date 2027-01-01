@testable import ModoraCore
import ModoraModule
import ModoraTesting
import ModoraService
import ModoraRouter
import XCTest

private final class RecordedScreen: SubApplication {
    func home(_ router: ModuleRouter) -> String { "home" }
}

private final class ProfileName {
    let name: String
    init(_ name: String) { self.name = name }
}

private struct ShowProfile: ModuleRoute {}

@RouteProvider
private enum ProfileRoutes {
    @Route
    static func profile(_ route: ShowProfile, context: RouteContext) throws -> String {
        try context.resolve(ProfileName.self).name
    }
}

/// 请求异步投递会持有当时的宿主回调。回调释放后就能断言旧会话事件确实被丢弃，
/// 无需固定延时、重复 yield 或在正式调度器中保留测试用 Task。
private final class DeliveryLifetime {
    let finished: XCTestExpectation
    init(_ finished: XCTestExpectation) { self.finished = finished }
    deinit { finished.fulfill() }
}

@MainActor
final class TestRecorderTests: XCTestCase {
    /// 真实路由只认识服务契约；替身由单次测试的环境提供，展示断言和事务断言互不依赖。
    func testPreviewReplacementAndRouteAssertion() async throws {
        let navigation = NavigationRecorder()
        let manager = ModoraManager.testing(types: [ProfileRoutes.self], navigator: navigation) {
            $0.override(ServiceFactory(ProfileName.self, scope: .scene) { ProfileName("Preview") })
        }
        let recorder = TestRecorder(manager)
        let token = try await manager.openAndWait(ShowProfile())
        let completed = try await recorder.waitForRequest(timeout: 3) {
            $0.destinationPresentationID == token
        }
        XCTAssertTrue(completed.succeeded)
        XCTAssertEqual(manager.currentPage as? String, "Preview")
        XCTAssertEqual(navigation.tokens, [token])
        XCTAssertEqual(recorder.transactions.last, .committed)
        manager.resetSession()
        await manager.waitUntilIdle()
        XCTAssertEqual(navigation.cleared, [token])
    }

    func testObserversDoNotReplaceHostOrCrossWindows() async throws {
        let manager = ModoraManager.testing(types: [RecordedScreen.self])
        let other = ModoraManager.testing(types: [])
        let isolated = TestRecorder(other)
        manager.onDiagnosticEvent = { _ in XCTFail("旧的宿主回调不能被记录器保留") }
        let first = TestRecorder(manager)
        let second = TestRecorder(manager)
        var phases: [DiagnosticEvent.Phase] = []
        manager.onDiagnosticEvent = { event in
            phases.append(event.phase)
            manager.reportExternalExit()  // 重入的诊断不能递归通知。
        }
        manager.connect(SceneContext())
        manager.transition(to: .foregroundActive)
        await manager.waitUntilIdle()
        manager.open(try XCTUnwrap(manager.descriptor(for: RecordedScreen.self)))
        await manager.waitUntilIdle()
        XCTAssertFalse(phases.isEmpty)
        XCTAssertEqual(first.transactions, phases)
        XCTAssertEqual(second.transactions, phases)
        XCTAssertFalse(first.modules.isEmpty)
        XCTAssertEqual(first.modules.map(\.0), second.modules.map(\.0))
        XCTAssertGreaterThan(first.lifecycle.count, 1)
        XCTAssertEqual(first.lifecycle.count, second.lifecycle.count)
        XCTAssertEqual(isolated.lifecycle.count, 1)
        XCTAssertTrue(
            isolated.modules.isEmpty && isolated.transactions.isEmpty && isolated.requests.isEmpty
        )
        second.stop()
        manager.reportExternalExit()
        XCTAssertEqual(first.transactions.count, second.transactions.count + 1)
        first.stop()
        XCTAssertNil(manager.testSink)
        manager.onDiagnosticEvent = nil
    }

    func testTerminalSnapshotAndStopDuringCompletion() async {
        let manager = ModoraManager.testing(types: [])
        let first = TestRecorder(manager)
        let second = TestRecorder(manager)
        var late: TestRecorder?
        let delivered = expectation(description: "首次终态只投递一次")
        var ids: [UUID] = []
        manager.onRequestEvent = { _ in XCTFail("宿主已替换回调") }
        let request = ScheduledRequest(manager, cancellation: nil, page: nil) { _ in
            late = TestRecorder(manager)
            first.stop()
            first.stop()
            manager.onRequestEvent = { event in
                ids.append(event.id)
                delivered.fulfill()
            }
        }
        request.reject(RequestFailure.unavailable)
        request.reject(RequestFailure.replaced)
        await fulfillment(of: [delivered], timeout: 3)
        XCTAssertEqual(ids.count, 1)
        XCTAssertEqual(second.requests.map(\.id), ids)
        XCTAssertTrue(first.requests.isEmpty)
        XCTAssertEqual(late?.requests.count, 0)
    }

    /// 终态快照不能保活最后一个订阅者。即使同一个管理器立即建立新观察集合，
    /// 已排队的事件也只属于原集合，宿主仍能收到原始事件。
    func testReplaceLastSubscriberBeforeDelivery() async {
        let manager = ModoraManager.testing(types: [])
        let delivered = expectation(description: "宿主收到请求")
        manager.onRequestEvent = { _ in delivered.fulfill() }
        var old: TestRecorder? = TestRecorder(manager)
        weak var released: TestRecorder?
        released = old
        let request = ScheduledRequest(manager, cancellation: nil, page: nil, completion: nil)
        request.reject(RequestFailure.unavailable)
        withExtendedLifetime(old) { XCTAssertNotNil(released) }
        old = nil
        XCTAssertNil(released)
        XCTAssertNil(manager.testSink)
        let fresh = TestRecorder(manager)
        await fulfillment(of: [delivered], timeout: 3)
        XCTAssertTrue(fresh.requests.isEmpty)
    }

    func testResetBetweenTerminationAndDelivery() async {
        let manager = ModoraManager.testing(types: [])
        let recorder = TestRecorder(manager)
        let finished = expectation(description: "异步投递已结束")
        manager.onRequestEvent = { [probe = DeliveryLifetime(finished)] _ in
            withExtendedLifetime(probe) { XCTFail("旧会话的请求不得进入新会话") }
        }
        let request = ScheduledRequest(manager, cancellation: nil, page: nil, completion: nil)
        request.reject(RequestFailure.unavailable)
        manager.onRequestEvent = nil
        manager.resetSession()
        await fulfillment(of: [finished], timeout: 3)
        await manager.waitUntilIdle()
        XCTAssertFalse(recorder.requests.contains { $0.id == request.id })
    }

    func testAutomaticReleaseAndNoHostCallbacks() async throws {
        let manager = ModoraManager.testing(types: [])
        let observer = TestRecorder(manager)
        for _ in 0..<1000 {
            weak var released: TestRecorder?
            do {
                let temporary = TestRecorder(manager)
                released = temporary
                withExtendedLifetime(temporary) { XCTAssertNotNil(released) }
            }
            XCTAssertNil(released)
        }
        manager.reportExternalExit()
        XCTAssertEqual(observer.transactions, [.committed])
        let request = ScheduledRequest(manager, cancellation: nil, page: nil, completion: nil)
        request.reject(RequestFailure.unavailable)
        _ = try await observer.waitForRequest(timeout: 3) { $0.id == request.id }
        XCTAssertEqual(observer.requests.map(\.id), [request.id])
        observer.stop()
        XCTAssertNil(manager.testSink)
    }

    /// 同一种路由连续展示时，历史首条成功事件不能代替新展示的确认。
    func testRepeatedPresentationsMatchOnlyTheirOwnToken() async throws {
        let manager = ModoraManager.testing(
            types: [ProfileRoutes.self],
            navigator: NavigationRecorder()
        ) {
            $0.override(ServiceFactory(ProfileName.self, scope: .scene) { ProfileName("Preview") })
        }
        let recorder = TestRecorder(manager)
        defer { recorder.stop() }
        var tokens = Set<UUID>()
        for _ in 0..<3 {
            let token = try await manager.openAndWait(ShowProfile())
            let event = try await recorder.waitForRequest(timeout: 3) {
                $0.destinationPresentationID == token
            }
            XCTAssertTrue(tokens.insert(token).inserted)
            XCTAssertTrue(event.succeeded)
        }
        let first = try await recorder.waitForRequest(timeout: 0) { $0.succeeded }
        XCTAssertEqual(first.id, recorder.requests.first?.id)
    }

    /// 旧请求可以在新请求之后才完成。按请求身份匹配，不靠固定延时或历史数组下标。
    func testLateCompletionKeepsOriginalIdentity() async throws {
        let manager = ModoraManager.testing(types: [])
        let recorder = TestRecorder(manager)
        defer { recorder.stop() }
        let old = ScheduledRequest(manager, cancellation: nil, page: nil, completion: nil)
        let new = ScheduledRequest(manager, cancellation: nil, page: nil, completion: nil)
        new.reject(RequestFailure.unavailable)
        _ = try await recorder.waitForRequest(timeout: 3) { $0.id == new.id }
        old.reject(RequestFailure.unavailable)
        _ = try await recorder.waitForRequest(timeout: 3) { $0.id == old.id }
        XCTAssertEqual(recorder.requests.map(\.id), [new.id, old.id])
    }

    func testWaitHistoryConcurrentWindowsAndStop() async throws {
        let manager = ModoraManager.testing(types: [])
        let other = ModoraManager.testing(types: [])
        let observer = TestRecorder(manager)
        let isolated = TestRecorder(other)
        let request = ScheduledRequest(manager, cancellation: nil, page: nil, completion: nil)
        let tasks = (0..<100).map { _ in
            Task { @MainActor in
                try await observer.waitForRequest(timeout: 5) { $0.id == request.id }
            }
        }
        request.reject(RequestFailure.unavailable)
        for task in tasks {
            let event = try await task.value
            XCTAssertEqual(event.id, request.id)
        }
        XCTAssertTrue(isolated.requests.isEmpty)
        observer.stop()
        let past = try await observer.waitForRequest(timeout: 0) { _ in true }
        XCTAssertEqual(past.id, request.id)
        do {
            _ = try await observer.waitForRequest(timeout: 1) { _ in false }
            XCTFail("已停止的记录器不得继续等待")
        } catch is CancellationError {}
    }

    func testWaitTimeoutCancelAndReentrantStop() async throws {
        let manager = ModoraManager.testing(types: [])
        let observer = TestRecorder(manager)
        do {
            _ = try await observer.waitForRequest(timeout: 0.005) { _ in true }
            XCTFail("空记录应超时")
        } catch TestRecorder.WaitError.timedOut {}
        let cancelled = Task { @MainActor in
            try await observer.waitForRequest(timeout: 5) { _ in false }
        }
        await Task.yield()
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("取消必须唤醒等待者")
        } catch is CancellationError {}
        // 先登记，随后主执行器异步投递，在匹配回调内停止，验证续体不会恢复两次。
        let request = ScheduledRequest(manager, cancellation: nil, page: nil, completion: nil)
        request.reject(RequestFailure.unavailable)
        do {
            _ = try await observer.waitForRequest(timeout: 5) { _ in
                observer.stop()
                return true
            }
            XCTFail("停止应优先结束尚未完成的等待")
        } catch is CancellationError {}
        XCTAssertNil(manager.testSink)
    }

    func testWaiterReleasesPredicateAndTemporaryRecorder() async throws {
        let manager = ModoraManager.testing(types: [])
        weak var payload: ProfileName?
        do {
            let value = ProfileName("capture")
            payload = value
            _ = try await TestRecorder(manager).waitForRequest(timeout: 0.005) { _ in
                value.name.isEmpty
            }
            XCTFail("临时记录器仍应正常超时")
        } catch TestRecorder.WaitError.timedOut {}
        XCTAssertNil(payload)
        XCTAssertNil(manager.testSink)
    }

    func testPredicateResetCannotInterruptHostDelivery() async throws {
        let manager = ModoraManager.testing(types: [])
        let first = TestRecorder(manager)
        let second = TestRecorder(manager)
        let original = manager.contextGeneration
        var hostGeneration: UUID?
        manager.onRequestEvent = { [weak manager] _ in hostGeneration = manager?.contextGeneration }
        let request = ScheduledRequest(manager, cancellation: nil, page: nil, completion: nil)
        request.reject(RequestFailure.unavailable)
        _ = try await first.waitForRequest(timeout: 3) { event in
            XCTAssertEqual(hostGeneration, original)
            XCTAssertEqual(second.requests.map(\.id), [event.id])
            manager.resetSession()
            return true
        }
        XCTAssertNotEqual(manager.contextGeneration, original)
    }
}
