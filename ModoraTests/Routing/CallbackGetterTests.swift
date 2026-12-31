import ModoraModule
import ModoraRouter
import XCTest

private struct Getter: CallbackRoute {
    struct Callbacks {
        let cancel: () -> Void
        let fire: () -> Void
        var onTap: (() -> Void)? {
            cancel()
            return fire
        }
    }
}
@RouteProvider
private enum Pages {
    @Route
    static func page(_ route: Getter, router: ModuleRouter) -> ModuleRouter { router }
}
/// 读取计算属性期间可能同步重置会话，调用闭包之前必须再次验证权限。
@MainActor
final class CallbackGetterTests: XCTestCase {
    func testComputedHandlerCanInvalidateSession() async throws {
        let manager = ModoraManager(types: [Pages.self])
        var calls = 0
        let receipt = manager.open(
            Getter(),
            callbacks: .init(cancel: { manager.resetSession() }, fire: { calls += 1 })
        )
        _ = try await receipt.value()
        XCTAssertFalse(manager.currentRouter!.emit(Getter.self, callback: \.onTap))
        XCTAssertEqual(calls, 0)
        await manager.waitUntilIdle()
    }
}
