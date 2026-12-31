import ModoraModule
import ModoraRouter
import XCTest

private struct Events: CallbackRoute { typealias Callbacks = (Int) -> Void }
private struct Single: CallbackRoute {
    typealias Callbacks = (String) -> Void
}

@MainActor
private final class Slow: SubApplication, SubApplicationEntryValidating {
    static var gate: CheckedContinuation<Bool, Never>?
    static var old: ModuleRouter?
    static var destinations: [ModuleDestination] {
        [ModuleDestination(Events.self) { (_: Slow, _, router) in router }]
    }
    func validateEntry() async throws {
        XCTAssertTrue(!Self.old!.emit(Single.self, value: "forbidden"))
        let accepted = await withCheckedContinuation { Self.gate = $0 }
        if !accepted { throw CancellationError() }
    }
}
@RouteProvider
private enum Pages {
    @Route
    static func page(_ route: Single, router: ModuleRouter) -> ModuleRouter { router }
}
/// 候选页校验期间，旧页面仍可交互；只有候选失败时，旧页面排队的请求才可继续。
@MainActor
final class CallbackGateTests: XCTestCase {
    func testOldPageRequestSurvivesOnlyRejectedEntry() async throws {
        for accepted in [true, false] {
            let manager = ModoraManager(types: [Pages.self, Slow.self])
            var log = [String]()
            _ = try await manager.open(Single()) { log.append($0) }.value()
            let router = try XCTUnwrap(manager.currentRouter)
            Slow.old = router
            let candidate = manager.open(Events()) { _ in }
            for _ in 0..<1000 where Slow.gate == nil { await Task.yield() }
            guard Slow.gate != nil else { return XCTFail("未进入等待阶段") }
            XCTAssertTrue(router.emit(Single.self, value: "visible"))
            let next = router.open(Single()) { log.append($0) }
            XCTAssertTrue(!next.isFinished)
            Slow.gate?.resume(returning: accepted)
            Slow.gate = nil
            await manager.waitUntilIdle()
            let candidateToken = try? await candidate.value()
            let receipt = try? await next.value()
            XCTAssertTrue((candidateToken != nil) == accepted && (receipt == nil) == accepted)
            XCTAssertTrue(manager.currentRouter!.emit(Single.self, value: "new") != accepted)
            XCTAssertEqual(log, accepted ? ["visible"] : ["visible", "new"])
            Slow.old = nil
        }
    }
}
