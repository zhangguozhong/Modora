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
        manager.setRouteInterceptors([rule])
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

    }
}
