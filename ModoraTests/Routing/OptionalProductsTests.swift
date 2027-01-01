import Foundation
import ModoraDeepLink
import ModoraTesting
import ModoraService
import XCTest

private struct LinkPage: ModuleRoute { let id: Int }
@RouteProvider
private enum LinkRoutes {
    @Route
    static func page(_ request: LinkPage) -> Int { request.id }
}

@Registered
private final class OrderLink: DeepLinkMapping {
    static let pattern = "/orders/:id"
    static func route(_ parameters: DeepLinkParameters) throws -> any ModuleRoute {
        LinkPage(id: try parameters.value("id"))
    }
}

// 与静态检查中的固定段、占位段交叉样例对应。显式传入，避免影响自动发现的其他用例。
private enum FixedOrderLink: DeepLinkMapping {
    static let pattern = "/orders/detail"
    static func route(_ parameters: DeepLinkParameters) throws -> any ModuleRoute {
        LinkPage(id: 0)
    }
}

@Service
private final class Original {}
@MainActor
final class OptionalProductsTests: XCTestCase {
    func testOverlapIsCheckedAfterFiltering() throws {
        let origins = ["https://example.org"]
        let mappings: [any DeepLinkMapping.Type] = [OrderLink.self, FixedOrderLink.self]
        for order in [mappings, Array(mappings.reversed())] {
            XCTAssertThrowsError(try DeepLinkResolver(origins: origins, mappings: order)) {
                XCTAssertEqual($0 as? DeepLinkError, .ambiguousPattern)
            }
            // 同一源码目录中的声明可以分属不同白名单，冲突只针对实际启用的集合。
            var policy = DeepLinkPolicy()
            policy.includes = { $0 == FixedOrderLink.self }
            let links = try DeepLinkResolver(origins: origins, policy: policy, mappings: order)
            let url = try XCTUnwrap(URL(string: "https://example.org/orders/detail"))
            XCTAssertEqual((try links.route(for: url) as? LinkPage)?.id, 0)
        }
    }

    func testExternalAuthorizationAndAmbiguity() async throws {
        let links = try DeepLinkResolver(
            origins: ["https://example.org", "shop://orders"],
            mappings: [OrderLink.self]
        )
        let recorder = NavigationRecorder()
        let manager = ModoraManager.testing(types: [LinkRoutes.self], navigator: recorder)
        let token = try await manager.open(
            XCTUnwrap(URL(string: "https://example.org/orders/7")),
            using: links
        )
        XCTAssertEqual(recorder.tokens, [token])
        XCTAssertEqual(manager.currentPage as? Int, 7)
        for input in [
            "https://example.org.evil/orders/7", "https://u@example.org/orders/7",
            "http://example.org/orders/7", "https://example.org/orders/7?id=2",
            "https://example.org/orders/7%2F1", "https://example.org/orders/7?x=1&x=2",
            "https://example.org/orders/NaN"
        ] {
            let url = try XCTUnwrap(URL(string: input))
            XCTAssertThrowsError(try links.route(for: url))
        }
        XCTAssertThrowsError(
            try DeepLinkResolver(
                origins: ["https://example.org"],
                mappings: [OrderLink.self, OrderLink.self]
            )
        )
        XCTAssertTrue(
            try DeepLinkResolver(origins: ["https://example.org"]).route(
                for: XCTUnwrap(URL(string: "https://example.org/orders/1"))
            ) is LinkPage
        )
    }

    func testReplacementIsolation() async throws {
        let mock = Original()
        let manager = ModoraManager.testing(types: [Original.self]) {
            $0.override(ServiceFactory(Original.self, scope: .session, make: { mock }))
        }
        let other = ModoraManager.testing(types: [Original.self])
        XCTAssertTrue(manager.configurationIssues.isEmpty)
        let one = try await manager.service(Original.self)
        let two = try await other.service(Original.self)
        XCTAssertTrue(one === mock)
        XCTAssertFalse(two === mock)
        XCTAssertFalse(manager.applicationContext === other.applicationContext)
    }
}

extension OptionalProductsTests {
    func testClockAndCleanup() async throws {
        let clock = TestClock()
        weak var released: Original?
        try await ModoraManager.withTestManager(types: [Original.self]) { manager in
            released = try await manager.service(Original.self)
            let task = Task { try await clock.sleep(for: 2) }
            while clock.pendingCount == 0 { await Task.yield() }
            clock.advance(by: 1)
            XCTAssertEqual(clock.pendingCount, 1)
            clock.advance(by: 1)
            try await task.value
        }
        XCTAssertNil(released)
    }
}

extension OptionalProductsTests {
    /// Preview 与并发测试使用独立应用域，销毁一个宿主不应影响另一个相同契约。
    func testApplicationOverridesAreIndependent() async throws {
        let a = Original()
        let b = Original()
        func preview(_ mock: Original) -> ModoraManager {
            ModoraManager.testing(types: [Original.self]) {
                $0.override(ServiceFactory(Original.self, scope: .application, make: { mock }))
            }
        }
        let first = preview(a)
        let second = preview(b)
        let one = try await first.service(Original.self)
        let two = try await second.service(Original.self)
        XCTAssertTrue(one === a && two === b)
        first.destroyAllInstances()
        await first.waitUntilIdle()
        let next = try await second.service(Original.self)
        XCTAssertTrue(next === b)
    }
}
