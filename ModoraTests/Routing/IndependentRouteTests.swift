import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

final class IndependentRouteTests: XCTestCase {
    @MainActor
    func testMachOProviderDiscovery() async {
        let manager = ModoraManager()
        XCTAssertTrue(
            manager.routeProviders.contains {
                $0.routeProvider == DetailRoutes.self
            }
        )
        manager.open(DetailRequest(number: 4))
        await manager.waitUntilIdle()
        XCTAssertEqual(
            (manager.currentPage as? DetailPage)?.number,
            4,
            "\(String(describing: manager.lastError))"
        )
    }

    @MainActor
    func testNoSubApplicationAndScopeReplacement() async throws {
        let manager = ModoraManager(types: [DetailRoutes.self, RouteSource.self])
        XCTAssertTrue(manager.subApps.isEmpty)
        XCTAssertEqual(manager.bizModules.count, 1)
        manager.open(DetailRequest(number: 1))
        await manager.waitUntilIdle()
        let first = try XCTUnwrap(manager.currentPage as? DetailPage)
        XCTAssertTrue(first.api.prepared)
        XCTAssertTrue(first.reference === first.model.reference)
        XCTAssertNil(first.model.unavailable)
        weak var old: PageValue?
        old = first.reference
        manager.open(InvalidRequest())
        await manager.waitUntilIdle()
        XCTAssertNotNil(manager.lastError)
        XCTAssertTrue(old === first.model.reference)
        first.router.open(DetailRequest(number: 2))
        await manager.waitUntilIdle()
        XCTAssertNil(old)
        XCTAssertThrowsError(try first.$api.value())
        first.router.open(EmptyRequest())
        await manager.waitUntilIdle()
        XCTAssertEqual((manager.currentPage as? DetailPage)?.number, 2)
        manager.goBack()
        await manager.waitUntilIdle()
        XCTAssertEqual((manager.currentPage as? DetailPage)?.number, 1)
    }

    @MainActor
    func testPageDependencyProtectsProviderAndCascadeReleases() async throws {
        let manager = ModoraManager(types: [DetailRoutes.self, RouteSource.self])
        let source = try XCTUnwrap(manager.descriptor(for: RouteSource.self))
        manager.open(DetailRequest(number: 1))
        await manager.waitUntilIdle()
        let page = try XCTUnwrap(manager.currentPage as? DetailPage)
        manager.unload(source)
        await manager.waitUntilIdle()
        XCTAssertNotNil(manager.lastError)
        XCTAssertTrue(page.api.prepared)
        manager.unload(source, policy: .cascade)
        await manager.waitUntilIdle()
        XCTAssertNil(manager.currentPage)
        XCTAssertThrowsError(try page.$reference.value())
    }

    @MainActor
    func testLazyCoalescesAndExpires() async throws {
        let manager = ModoraManager(types: [DetailRoutes.self, RouteSource.self])
        manager.open(DetailRequest(number: 1))
        await manager.waitUntilIdle()
        let page = try XCTUnwrap(manager.currentPage as? DetailPage)
        let task = Task { @MainActor in
            try await page.model.later.get()
        }
        let value = try await page.model.later.get()
        let other = try await task.value
        XCTAssertTrue(value === other)
        manager.resetSession()
        await manager.waitUntilIdle()
        do {
            _ = try await page.model.later.get()
            XCTFail("失效页面不能再读取服务")
        } catch ModoraError.injectionEnded {}
    }

    @MainActor
    func testOwnerAndInlineRoutes() async throws {
        let manager = ModoraManager(types: [ExtraRoutes.self, InlineApp.self, RouteSource.self])
        let owner = try XCTUnwrap(manager.descriptor(for: InlineApp.self))
        manager.open(InlineRequest())
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.currentPage as? Bool, true)
        manager.open(ExtraRequest())
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.activeModuleID, owner.id)
        XCTAssertEqual(manager.currentPage as? Bool, true)
        manager.unload(owner)
        manager.open(ExtraRequest())
        await manager.waitUntilIdle()
        XCTAssertNil(manager.activeModuleID)
        XCTAssertTrue(manager.configurationIssues.isEmpty)
        manager.enable(owner)
        manager.open(ExtraRequest())
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.activeModuleID, owner.id)
    }
}
