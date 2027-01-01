import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

/// 仅通过测试显式传入，不能污染其他测试的自动发现目录。
private final class ThirdApp: SubApplication {
    static var destinations: [ModuleDestination] {
        [ModuleDestination(EmptyRequest.self) { (_: ThirdApp, _, _) in "third" }]
    }
}

private final class ConflictingApp: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(EmptyRequest.self) { (_: ConflictingApp, _, _) in
                "conflict"
            }
        ]
    }
}

@BizModule
private final class AutoConsumer: BizModule {
    @Injected
    var source: any SourceAPI
    @OptionalInjected
    var absent: OptionalValue?
    @LazyInjected(DeferredValue.self)
    var later
    var sawInjectedService = false
    var destroyedWithService = false

    func inject(_ context: InjectionContext) throws {
        sawInjectedService = try context.resolve(SourceAPI.self) === source
    }

    func moduleWillDestroy() {
        destroyedWithService = (try? $source.value()) != nil
    }
}

@BizModule
private final class BadScope: BizModule {
    @Injected
    var value: PageValue
}

private struct BackgroundRequest: ModuleRoute {}

@MainActor
private protocol Ready: AnyObject {}

private final class SlowProvider: BizModule, Ready {
    static var started = false
    static var provides: [Any.Type] {
        [Ready.self]
    }

    func prepare() async throws {
        Self.started = true
        try await Task.sleep(nanoseconds: 2_000_000_000)
    }
}

@MainActor
private struct SlowPage {
    @Injected
    var service: any Ready
}

@RouteProvider
private struct SlowRoutes {
    @Route
    func page(_ request: BackgroundRequest) -> SlowPage {
        SlowPage()
    }
}

final class RouteInjectionTests: XCTestCase {
    @MainActor
    func testAutomaticAndManualInjectionTogether() async throws {
        let manager = ModoraManager(types: [AutoConsumer.self, RouteSource.self])
        manager.start(AutoConsumer.self)
        await manager.waitUntilIdle()
        let consumer = try XCTUnwrap(
            manager.instances[ObjectIdentifier(AutoConsumer.self)] as? AutoConsumer
        )
        XCTAssertTrue(consumer.sawInjectedService)
        XCTAssertNil(consumer.absent)
        let deferred = try await consumer.later.value
        let same = try await consumer.later.value
        XCTAssertTrue(deferred === same)
        manager.destroyAllInstances()
        await manager.waitForCleanup()
        XCTAssertTrue(consumer.destroyedWithService)
        XCTAssertThrowsError(try consumer.$source.value())
    }

    @MainActor
    func testPageServiceCannotEscapeIntoModule() async {
        let manager = ModoraManager(types: [BadScope.self, RouteSource.self])
        manager.start(BadScope.self)
        await manager.waitUntilIdle()
        guard case .lifetimeMismatch = manager.lastError else {
            return XCTFail("模块不能直接获取 .page 服务")
        }
        XCTAssertTrue(manager.instances.isEmpty)
    }

    @MainActor
    func testConflictWithLegacyDestinationAndRebuild() async throws {
        // 三个来源依次卸载时，剩下两个仍然冲突。只有最后唯一的入口才允许展示。
        let manager = ModoraManager(types: [
            DetailRoutes.self, ConflictingApp.self, ThirdApp.self
        ])
        XCTAssertFalse(manager.canOpen(EmptyRequest()))
        manager.unload(try XCTUnwrap(manager.descriptor(for: ThirdApp.self)))
        await manager.waitUntilIdle()
        XCTAssertFalse(manager.canOpen(EmptyRequest()))
        manager.open(EmptyRequest())
        await manager.waitUntilIdle()
        guard case .duplicateRoute = manager.lastError else {
            return XCTFail("必须拒绝路由冲突")
        }
        manager.unload(try XCTUnwrap(manager.descriptor(for: ConflictingApp.self)))
        await manager.waitUntilIdle()
        XCTAssertTrue(manager.canOpen(EmptyRequest()))
        manager.open(EmptyRequest())
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.currentPage as? String, "empty")
    }

    @MainActor
    func testMissingServiceRollsBackWithoutReplacingOldPage() async {
        let manager = ModoraManager(types: [DetailRoutes.self])
        manager.open(EmptyRequest())
        manager.open(DetailRequest(number: 7))
        await manager.waitUntilIdle()
        XCTAssertNotNil(manager.lastError)
        XCTAssertFalse(manager.canGoBack)
        XCTAssertEqual(manager.currentPage as? String, "empty")
    }

    @MainActor
    func testTwoWindowsDoNotShareInjectedValues() async throws {
        let types: [Any.Type] = [DetailRoutes.self, RouteSource.self]
        let left = ModoraManager(types: types)
        let right = ModoraManager(types: types)
        for manager in [left, right] {
            manager.connect(SceneContext())
            manager.open(DetailRequest(number: 1))
            await manager.waitUntilIdle()
        }
        let first = try XCTUnwrap(left.currentPage as? DetailPage)
        let second = try XCTUnwrap(right.currentPage as? DetailPage)
        XCTAssertFalse(first.api === second.api)
        XCTAssertFalse(first.reference === second.reference)
        left.disconnect()
        await left.waitUntilIdle()
        XCTAssertThrowsError(try first.$api.value())
        XCTAssertTrue(second.api.prepared)
        XCTAssertTrue(second.model.reference === second.reference)
    }

    @MainActor
    func testResetWhilePreparingPageDependency() async {
        let manager = ModoraManager(types: [SlowProvider.self, SlowRoutes.self])
        SlowProvider.started = false
        manager.open(BackgroundRequest())
        for _ in 0..<1000 where !SlowProvider.started {
            await Task.yield()
        }
        XCTAssertTrue(SlowProvider.started)
        manager.resetSession()
        await manager.waitUntilIdle()
        XCTAssertNil(manager.currentPage)
        XCTAssertTrue(manager.instances.isEmpty)
    }

    @MainActor
    func testBoundGroupCannotBeRemovedUnderVisiblePage() async throws {
        let manager = ModoraManager(types: [InlineApp.self, RouteSource.self, ExtraRoutes.self])
        let provider = try XCTUnwrap(manager.descriptor(for: ExtraRoutes.self))
        manager.open(ExtraRequest())
        manager.unload(provider)
        await manager.waitUntilIdle()
        guard case .unloadRejected = manager.lastError else {
            return XCTFail("活动页面必须保护所属路由组")
        }
        manager.open(InlineRequest())
        manager.unload(provider)
        await manager.waitUntilIdle()
        XCTAssertFalse(manager.canGoBack)
        XCTAssertEqual(manager.currentPage as? Bool, true)
    }
}
