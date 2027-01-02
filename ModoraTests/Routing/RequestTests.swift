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

private struct ReceiptSource: ModuleRoute {}
private struct ReceiptTarget: CallbackRoute {
    typealias Callbacks = (String) -> Void
}

@MainActor
private final class ReceiptFirst: SubApplication {
    static var destinations: [ModuleDestination] {
        [ModuleDestination(ReceiptSource.self) { (_: ReceiptFirst, _, router) in router }]
    }
}

@MainActor
private final class ReceiptSecond: SubApplication {
    static var entered: (() -> Void)?
    static var destinations: [ModuleDestination] {
        [ModuleDestination(ReceiptTarget.self) { (_: ReceiptSecond, _, router) in router }]
    }
    func subAppDidEnter() {
        Self.entered?()
    }
}

@MainActor
private final class ReceiptHost: ModuleNavigator {
    var deliveries = 0
    func navigate(_ change: ModuleNavigation) {
        if change.presentation != nil { deliveries += 1 }
    }
}

extension RequestTests {
    /// 复现发布导致的自取消。只靠“任务是否取消”判断回执会误退订，
    /// 在进入回调中转后台时还会把尚未交付的成功导航提前结算成取消。
    func testPageTaskPreservesCallbackAcrossPublication() async throws {
        for (background, separate) in [(false, false), (true, false), (true, true)] {
            let host = ReceiptHost()
            var config = ModoraConfiguration(navigation: .init(timing: .whenActive))
            config.timeout.navigationDeferral = 5
            let manager = ModoraManager(
                types: [ReceiptFirst.self, ReceiptSecond.self],
                configuration: config,
                navigator: host
            )
            manager.connect(SceneContext())
            manager.transition(to: .foregroundActive)
            _ = try await manager.openAndWait(ReceiptSource())
            let source = try XCTUnwrap(manager.currentRouter)
            ReceiptSecond.entered = {
                if background { manager.transition(to: .background) }
            }
            defer { ReceiptSecond.entered = nil }
            var request: NavigationRequest?
            var receipt: UUID?
            var events: [String] = []
            let task = try XCTUnwrap(
                source.task {
                    let pending = request ?? source.open(ReceiptTarget()) { events.append($0) }
                    request = pending
                    do {
                        receipt = try await pending.value()
                    } catch {
                        XCTFail("交付不应被旧页取消：\\(error)")
                    }
                }
            )
            // 按钮回调也可先启动受管等待者、同步提交句柄，两个动作所在的任务上下文不同。
            // 主执行器首次让出前完成赋值，确保等待者读到同一个请求。
            if separate {
                request = source.open(ReceiptTarget()) { events.append($0) }
            }
            for _ in 0..<1000 where request == nil { await Task.yield() }
            await manager.waitUntilIdle()
            let pending = try XCTUnwrap(request)
            XCTAssertTrue(task.isCancelled)
            if background {
                for _ in 0..<10 { await Task.yield() }
                XCTAssertEqual(host.deliveries, 1)
                XCTAssertFalse(pending.isFinished)
                manager.transition(to: .foregroundActive)
            }
            await manager.waitUntilIdle()
            await task.value
            let token = try await pending.value()
            XCTAssertEqual(receipt, token)
            XCTAssertEqual(token, manager.presentationID)
            XCTAssertEqual(host.deliveries, 2)
            let target = try XCTUnwrap(manager.currentRouter)
            XCTAssertTrue(target.emit(ReceiptTarget.self, value: "first"))
            pending.cancel()
            pending.cancel()
            XCTAssertFalse(target.emit(ReceiptTarget.self, value: "second"))
            XCTAssertEqual(events, ["first"])
            XCTAssertEqual(manager.presentationID, token)
        }
    }

    func testPageReceiptRejectsStaleSourceAndIsolatesWindows() async throws {
        let first = ModoraManager(types: [Picker.self])
        let other = ModoraManager(types: [Picker.self])
        _ = try await first.openAndWait(Select())
        let original = try await other.openAndWait(Select())
        let source = try XCTUnwrap(first.currentRouter)
        let foreign = try XCTUnwrap(other.currentRouter)
        var receipt: UUID?
        let task = try XCTUnwrap(
            source.task {
                do {
                    _ = try await foreign.openAndWait(Select())
                    XCTFail("不能跨窗口提交")
                } catch {}
                do {
                    receipt = try await source.openAndWait(Select())
                } catch {
                    XCTFail("当前页的导航应当成功：\\(error)")
                }
            }
        )
        await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertNotNil(receipt)
        XCTAssertEqual(receipt, first.presentationID)
        XCTAssertEqual(original, other.presentationID)
        do {
            _ = try await source.submit(Select()).value()
            XCTFail("旧路由器不能重新获得权限")
        } catch ModoraError.injectionEnded {}
        XCTAssertEqual(receipt, first.presentationID)
    }

    func testCancelBeforePageSubmissionAndWhileQueued() async throws {
        let manager = ModoraManager(types: [Picker.self])
        let original = try await manager.openAndWait(Select())
        let source = try XCTUnwrap(manager.currentRouter)
        let task = try XCTUnwrap(
            source.task {
                withUnsafeCurrentTask { $0?.cancel() }
                do {
                    _ = try await source.openAndWait(Select())
                    XCTFail("取消后不能入队")
                } catch is CancellationError {} catch { XCTFail("\\(error)") }
            }
        )
        await task.value
        let request = source.submit(Select())
        request.cancel()
        do {
            _ = try await request.value()
            XCTFail("排队中的取消应该生效")
        } catch is CancellationError {}
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.presentationID, original)
    }
}

extension RequestTests {
    /// 已提交不等于已交付。即使来源任务已取消，主动撤销与超时也必须按各自的原因结算，
    /// 释放闭包捕获的对象，不能在下一次前台激活时恢复订阅。
    func testDeferredPageReceiptHasOneTerminalOutcome() async throws {
        for explicit in [false, true] {
            let host = ReceiptHost()
            var config = ModoraConfiguration(navigation: .init(timing: .whenActive))
            config.timeout.navigationDeferral = explicit ? 5 : 0.1
            let manager = ModoraManager(
                types: [ReceiptFirst.self, ReceiptSecond.self],
                configuration: config,
                navigator: host
            )
            manager.connect(SceneContext())
            manager.transition(to: .foregroundActive)
            _ = try await manager.openAndWait(ReceiptSource())
            let source = try XCTUnwrap(manager.currentRouter)
            ReceiptSecond.entered = { manager.transition(to: .background) }
            defer { ReceiptSecond.entered = nil }
            var request: NavigationRequest?
            weak var captured: NSObject?
            func submit() -> NavigationRequest {
                let probe = NSObject()
                captured = probe
                return source.open(ReceiptTarget()) { _ in
                    withExtendedLifetime(probe) { XCTFail("回调已失效") }
                }
            }
            func check(_ pending: NavigationRequest) async {
                do {
                    _ = try await pending.value()
                    XCTFail("不应生成成功回执")
                } catch {
                    if explicit {
                        XCTAssertTrue(error is CancellationError)
                    } else {
                        XCTAssertEqual(error as? RequestFailure, .activationTimeout)
                    }
                }
            }
            let task = try XCTUnwrap(
                source.task {
                    let pending = submit()
                    request = pending
                    await check(pending)
                }
            )
            for _ in 0..<1000 where request == nil { await Task.yield() }
            await manager.waitUntilIdle()
            let pending = try XCTUnwrap(request)
            XCTAssertTrue(task.isCancelled)
            if explicit { pending.cancel() }
            await task.value
            XCTAssertNil(captured)
            manager.transition(to: .foregroundActive)
            await manager.waitUntilIdle()
            await check(pending)
            XCTAssertFalse(manager.currentRouter?.emit(ReceiptTarget.self, value: "late") == true)
        }
    }
}
