import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

private struct CardRequest: TypedRoute {
    typealias Output = CardResult
}

private struct CountRequest: TypedRoute {
    typealias Output = Int?
    let number: Int?
}

private struct ExecuteRequest: ActionRoute {
    let receiver: @MainActor () -> Void
}

@Injectable
@MainActor
private final class CardResult: NSObject {
    @Injected
    var value: PageValue
    @Injected
    var router: ModuleRouter
    @LazyInjected(DeferredValue.self)
    var later
}

@RouteProvider
private enum CardRoutes {
    @Route
    static func card(_ request: CardRequest) -> CardResult {
        CardResult()
    }

    #if os(iOS)
    @Route
    static func mobileCount(_ request: CountRequest) -> Int? {
        request.number
    }
    #elseif os(macOS)
    #if canImport(Foundation)
    @Route
    static func count(_ request: CountRequest) -> Int? {
        request.number
    }
    #endif
    #endif

    @Route
    static func run(_ request: ExecuteRequest, context: RouteContext) throws {
        _ = try context.resolve(PageValue.self)
        request.receiver()
    }
}

final class RouteResolutionTests: XCTestCase {
    @MainActor
    func testTypedResultAndActionPreserveNavigation() async throws {
        let m = ModoraManager(types: [RouteSource.self, CardRoutes.self, DetailRoutes.self])
        XCTAssertTrue(m.canOpen(CardRequest()))
        XCTAssertFalse(m.canOpen(ExtraRequest()))
        m.open(EmptyRequest())
        await m.waitUntilIdle()
        let original = m.presentationID
        let router = try XCTUnwrap(m.currentRouter)
        var count = 0
        let action = ExecuteRequest {
            count += 1
        }
        XCTAssertFalse(router.canOpen(action))
        try await router.perform(action)
        XCTAssertEqual(count, 1)
        let absent = try await router.resolve(CountRequest(number: nil))
        XCTAssertNil(absent)
        let present = try await m.resolve(CountRequest(number: 5))
        XCTAssertEqual(present, 5)
        let old = try await m.resolve(EmptyRequest(), as: String.self)
        XCTAssertEqual(old, "empty")
        XCTAssertEqual(m.presentationID, original)
        XCTAssertFalse(m.canGoBack)
        m.open(action)
        await m.waitUntilIdle()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(m.presentationID, original)
    }

    @MainActor
    func testDetachedScopeReleaseAndLazyProtection() async throws {
        let m = ModoraManager(types: [RouteSource.self, CardRoutes.self, DetailRoutes.self])
        var first: CardResult? = try await m.resolve(CardRequest())
        weak var old: PageValue?
        old = first?.value
        let second = try await m.resolve(CardRequest())
        XCTAssertFalse(old === second.value)
        let router = try XCTUnwrap(first?.router)
        router.open(EmptyRequest())
        await m.waitUntilIdle()
        XCTAssertEqual(m.currentPage as? String, "empty")
        _ = try await second.later.get()
        first = nil
        for _ in 0..<20 where old != nil {
            await Task.yield()
            await m.waitUntilIdle()
        }
        XCTAssertNil(old)
        XCTAssertFalse(router.canOpen(CardRequest()))
        let source = try XCTUnwrap(m.descriptor(for: RouteSource.self))
        m.unload(source)
        await m.waitUntilIdle()
        XCTAssertFalse(m.disabledModuleIDs.contains(source.id))
        XCTAssertNoThrow(try second.$value.value())
        m.unload(source, policy: .cascade)
        await m.waitUntilIdle()
        XCTAssertThrowsError(try second.$value.value())
        XCTAssertEqual(m.currentPage as? String, "empty")
    }

    @MainActor
    func testResultResetAndWrongOutputRollback() async throws {
        let m = ModoraManager(types: [RouteSource.self, CardRoutes.self])
        do {
            _ = try await m.resolve(CardRequest(), as: String.self)
            XCTFail("错误返回类型必须回滚")
        } catch ModoraError.invalidDestination {}
        XCTAssertTrue(m.instances.isEmpty)
        let card = try await m.resolve(CardRequest())
        let oldRouter = card.router
        m.resetSession()
        await m.waitUntilIdle()
        XCTAssertThrowsError(try card.$value.value())
        do {
            _ = try await oldRouter.resolve(CardRequest())
            XCTFail("旧会话不得重新创建服务")
        } catch ModoraError.injectionEnded {}
    }

    @MainActor
    func testResolveValueCopiesAndWindowIsolation() async throws {
        let m = ModoraManager(types: [DetailRoutes.self, RouteSource.self])
        let other = ModoraManager(types: [DetailRoutes.self, RouteSource.self])
        let request = DetailRequest(number: 7)
        let one = try await m.resolve(request, as: DetailPage.self)
        let two = try await other.resolve(request, as: DetailPage.self)
        m.resetSession()
        await m.waitUntilIdle()
        await other.waitUntilIdle()
        XCTAssertThrowsError(try one.$reference.value())
        XCTAssertTrue(try two.$reference.value() === two.model.reference)
    }
}

extension RouteResolutionTests {
    @MainActor
    func testResolvePermissionsAndRegistrationChanges() async throws {
        let m = ModoraManager(types: [CardRoutes.self, RouteSource.self])
        let group = try XCTUnwrap(m.descriptor(for: CardRoutes.self))
        m.shouldOpenRoute = { _ in
            false
        }
        XCTAssertTrue(m.canOpen(CardRequest()))
        do {
            _ = try await m.resolve(CardRequest())
            XCTFail("resolve 不得绕过访问控制")
        } catch ModoraError.navigationRejected {}
        XCTAssertTrue(m.instances.isEmpty)
        m.shouldOpenRoute = nil
        m.unload(group)
        await m.waitUntilIdle()
        XCTAssertFalse(m.canOpen(CardRequest()))
        m.enable(group)
        await m.waitUntilIdle()
        XCTAssertTrue(m.canOpen(CardRequest()))
    }

    @MainActor
    func testPerformCannotBeResolvedOrCancelledIntoSideEffects() async throws {
        let m = ModoraManager(types: [CardRoutes.self, RouteSource.self])
        var counter = 0
        let request = ExecuteRequest {
            counter += 1
        }
        let cancelled = Task { @MainActor in
            try await m.perform(request)
        }
        cancelled.cancel()
        do {
            try await cancelled.value
            XCTFail("已取消的操作不应执行")
        } catch is CancellationError {}
        do {
            _ = try await m.resolve(request, as: Void.self)
            XCTFail("操作路由只允许 perform")
        } catch ModoraError.invalidDestination {}
        XCTAssertEqual(counter, 0)
        try await m.perform(request)
        await m.waitUntilIdle()
        XCTAssertEqual(counter, 1)
        XCTAssertNil(m.currentPage)
        XCTAssertTrue(m.instances.isEmpty)
    }

    @MainActor
    func testBoundAndInlineResolveWithoutPresentation() async throws {
        let m = ModoraManager(types: [InlineApp.self, ExtraRoutes.self, RouteSource.self])
        let bound = try await m.resolve(ExtraRequest(), as: Bool.self)
        let inline = try await m.resolve(InlineRequest(), as: Bool.self)
        XCTAssertTrue(bound && inline)
        XCTAssertNil(m.presentationID)
        XCTAssertFalse(m.canGoBack)
    }
}
