import Foundation
import ModoraRouter
import XCTest

private struct Events: CallbackRoute { typealias Callbacks = (Int) -> Void }
private struct Single: CallbackRoute {
    typealias Callbacks = (String) -> Void
}

@MainActor
private final class Rule: RouteInterceptor {
    var block = false
    var gate: CheckedContinuation<Void, Never>?
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        if block {
            await withCheckedContinuation { gate = $0 }
            return .allow
        }
        return .redirect(Events())
    }
}
@RouteProvider
private enum Pages {
    @Route
    static func page(_ route: Single, router: ModuleRouter) -> ModuleRouter { router }
    @Route
    static func other(_ route: Events, router: ModuleRouter) -> ModuleRouter { router }
}
/// 带订阅的重定向必须拒绝。拦截器即使延迟返回，也不能保活已取消的回调。
@MainActor
final class CallbackReviewTests: XCTestCase {
    func testDeniedRedirectAndCancellationDuringReview() async throws {
        let manager = ModoraManager(types: [Pages.self])
        let rule = Rule()
        let baseline = manager.diagnosticSnapshot()
        var requests: [RequestEvent] = []
        var reviews = Set<UUID>()
        var options = RouteReviewOptions()
        options.observe = { reviews.insert($0.id) }
        manager.onRequestEvent = { requests.append($0) }
        manager.setRouteInterceptors([rule], options: options)
        do {
            _ = try await manager.open(Single()) { _ in XCTFail("意外执行") }.value()
            XCTFail("意外执行")
        } catch RouteAccessError.incompatibleDecision {}
        rule.block = true
        weak var probe: NSObject?
        func submit() -> NavigationRequest {
            let object = NSObject()
            probe = object
            return manager.open(Single()) { _ in withExtendedLifetime(object) {} }
        }
        let receipt = submit()
        for _ in 0..<1000 where rule.gate == nil { await Task.yield() }
        guard rule.gate != nil else { return XCTFail("未进入审核阶段") }
        XCTAssertNotNil(probe)
        receipt.cancel()
        do {
            _ = try await receipt.value()
            XCTFail("意外执行")
        } catch is CancellationError {}
        XCTAssertTrue(probe == nil)
        rule.gate?.resume()
        rule.gate = nil
        await manager.waitUntilIdle()
        XCTAssertTrue(manager.currentRouter == nil)
        // 先拒绝重定向，再取消暂停中的审核。二者均未创建展示事务。
        // 事件由主执行器异步交付，按身份归组，不依赖回调顺序。
        for _ in 0..<1000 where requests.count < 2 || reviews.count < 2 {
            await Task.yield()
        }
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(reviews.count, 2)
        XCTAssertEqual(Set(requests.map(\.id)), reviews)
        XCTAssertEqual(requests.filter(\.cancelled).count, 1)
        XCTAssertTrue(requests.allSatisfy { !$0.succeeded && $0.operationID == nil })
        let after = manager.diagnosticSnapshot()
        XCTAssertEqual(after.subscriptionCount, baseline.subscriptionCount)
        XCTAssertEqual(after.pendingCommands, baseline.pendingCommands)

    }
}
