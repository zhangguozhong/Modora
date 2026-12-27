import ModoraModule
import ModoraRouter
import XCTest

private final class AssemblyApp: SubApplication {}
private struct AssemblyRequest: ModuleRoute {}

/// 手写的旧业务声明不能依赖新版宏改写所有者类型。
private enum AssemblyRoutes: RouteProviding {
    static var modoraOwner: (any SubApplication.Type)? {
        AssemblyApp.self
    }
    static func modoraDestinations(for owner: any ApplicationModule.Type) -> [ModuleDestination] {
        [
            ModuleDestination(contextFree: AssemblyRequest.self, owner: owner) { _ in
                AssemblyRequest()
            }
        ]
    }
}

final class CapabilityAssemblyTests: XCTestCase {
    @MainActor
    func testLegacyOwnerAndRegistrationIdentityAcrossWindows() async throws {
        let types: [Any.Type] = [
            AssemblyApp.self, AssemblyRoutes.self, modoraRouteType(AssemblyRoutes.self)
        ]
        let first = ModoraManager(types: types)
        let second = ModoraManager(types: types)
        XCTAssertEqual(first.routeProviders.count, 1)
        XCTAssertTrue(first.canOpen(AssemblyRequest()))
        first.unload(try XCTUnwrap(first.subApps.first))
        await first.waitUntilIdle()
        XCTAssertFalse(first.canOpen(AssemblyRequest()))
        XCTAssertTrue(second.canOpen(AssemblyRequest()))
    }

    @MainActor
    func testMissingRouterReportsFailureEvenAfterOtherWindowWasConfigured() async {
        let configured = ModoraManager(types: [AssemblyApp.self, AssemblyRoutes.self])
        let empty = ModoraManager(types: [])
        empty.open(AssemblyRequest())
        await empty.waitUntilIdle()
        guard case .routeNotFound? = empty.lastError else {
            return XCTFail("未安装路由能力时不应静默丢弃请求")
        }
        XCTAssertTrue(configured.canOpen(AssemblyRequest()))
    }
}
