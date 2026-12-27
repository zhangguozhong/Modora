import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

private struct LazyRequest: ModuleRoute {}

@RouteProvider
private struct LazyRoutes {
    @Route
    func page(_ request: LazyRequest) -> LazyPage {
        LazyPage()
    }
}

@Injectable
@MainActor
private final class LazyPage {
    @LazyInjected(SourceAPI.self)
    var api

    @Injected
    var router: ModuleRouter
}

private final class IncorrectProvider: BizModule {
    static var provides: [Any.Type] {
        [SourceAPI.self]
    }
}

final class DeferredRouteTests: XCTestCase {
    /// 只打开页面时不创建延迟服务。首次获取后才出现依赖边，退出页面时解除该边。
    @MainActor
    func testLazyModuleIsPreparedOnDemandAndProtected() async throws {
        let manager = ModoraManager(types: [LazyRoutes.self, RouteSource.self, DetailRoutes.self])
        let source = try XCTUnwrap(manager.descriptor(for: RouteSource.self))
        manager.open(LazyRequest())
        await manager.waitUntilIdle()
        let page = try XCTUnwrap(manager.currentPage as? LazyPage)
        XCTAssertNil(manager.instances[source.id])
        let service = try await page.api.get()
        XCTAssertTrue(service.prepared)
        manager.unload(source)
        await manager.waitUntilIdle()
        XCTAssertFalse(manager.disabledModuleIDs.contains(source.id))
        page.router.open(EmptyRequest())
        manager.unload(source)
        await manager.waitUntilIdle()
        XCTAssertTrue(manager.disabledModuleIDs.contains(source.id))
        XCTAssertThrowsError(try page.$router.value())
    }

    /// 即使提供者声明了错误的协议，也不能把错误实例提交到窗口。
    @MainActor
    func testInvalidLazyProviderRollsBackAndDoesNotPoisonPage() async throws {
        let manager = ModoraManager(types: [LazyRoutes.self, IncorrectProvider.self])
        manager.open(LazyRequest())
        await manager.waitUntilIdle()
        let page = try XCTUnwrap(manager.currentPage as? LazyPage)
        for _ in 0..<2 {
            do {
                _ = try await page.api.get()
                XCTFail("错误实现不应通过协议校验")
            } catch ModoraError.invalidService {}
            XCTAssertNil(manager.instances[ObjectIdentifier(IncorrectProvider.self)])
            XCTAssertTrue(manager.currentPage as? LazyPage === page)
        }
    }
}
