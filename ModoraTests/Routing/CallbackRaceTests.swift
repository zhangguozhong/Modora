import ModoraModule
import ModoraRouter
import XCTest

private struct Single: CallbackRoute {
    typealias Callbacks = (String) -> Void
}

@MainActor
private final class Slow: BizModule {
    static var gate: CheckedContinuation<Void, Never>?
    func prepare() async throws {
        await withCheckedContinuation { Self.gate = $0 }
    }
}
@RouteProvider
private enum Pages {
    @Route
    static func page(_ route: Single, router: ModuleRouter) -> ModuleRouter { router }
}
/// 连接状态先于调度生效，无关模块的异步初始化不应阻止当前页回调。
@MainActor
final class CallbackRaceTests: XCTestCase {
    func testReconnectDuringUnrelatedPreparation() async throws {
        let manager = ModoraManager(types: [Pages.self, Slow.self])
        manager.connect(SceneContext())
        manager.transition(to: .foregroundActive)
        _ = try await manager.open(Single()) { _ in XCTFail("意外执行") }.value()
        manager.disconnect()
        let rejected = manager.open(Single()) { _ in XCTFail("意外执行") }
        XCTAssertTrue(rejected.isFinished)
        await manager.waitUntilIdle()
        manager.connect(SceneContext())
        manager.transition(to: .foregroundActive)
        var log = [String]()
        _ = try await manager.open(Single()) { log.append($0) }.value()
        manager.start(Slow.self)
        for _ in 0..<1000 where Slow.gate == nil { await Task.yield() }
        guard Slow.gate != nil else { return XCTFail("未进入等待阶段") }
        let router = try XCTUnwrap(manager.currentRouter)
        router.cancelResult()
        XCTAssertTrue(router.emit(Single.self, value: "ok") && log == ["ok"])
        Slow.gate?.resume()
        Slow.gate = nil
        await manager.waitUntilIdle()
    }
}
