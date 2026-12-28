import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

private struct Visit: ModuleRoute {
    let number: Int
}

private final class Page {}

private final class FirstScreen: SubApplication {
    func home(_ router: ModuleRouter) -> Page {
        Page()
    }
}

private final class SecondScreen: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Visit.self) { (_: SecondScreen, route, _) in
                route.number
            }
        ]
    }
}

private final class Service: BizModule {}

@MainActor
private final class Recorder: ModuleNavigator {
    // 只记录值，不保留页面，便于检查旧页面能否随替换和卸载而释放。
    var opened: [UUID] = []
    var returned: [UUID] = []
    var cleared: [UUID] = []
    var inspect: ((ModuleNavigation) -> Void)?

    func navigate(_ change: ModuleNavigation) {
        switch change {
        case .open(let target):
            opened.append(target.token)
        case .back(let target):
            returned.append(target.token)
        case .clear(let token):
            cleared.append(token)
        }
        inspect?(change)
    }
}

final class ModuleNavigatorTests: XCTestCase {
    @MainActor
    func testCommittedChangesAndFreshBackPage() async throws {
        let recorder = Recorder()
        let manager = ModoraManager(
            types: [FirstScreen.self, SecondScreen.self],
            navigator: recorder
        )
        let first = try XCTUnwrap(manager.descriptor(for: FirstScreen.self))
        recorder.inspect = { [weak manager] change in
            XCTAssertEqual(change.presentation?.token, manager?.presentationID)
            XCTAssertEqual(change.presentation?.id, manager?.activeModuleID)
            if let route = change.presentation?.route as? Visit {
                XCTAssertEqual(change.presentation?.page as? Int, route.number)
            }
        }
        manager.open(first)
        await manager.waitUntilIdle()
        weak var page: Page?
        page = manager.currentPage as? Page
        XCTAssertNotNil(page)
        manager.open(Visit(number: 1))
        manager.open(Visit(number: 2))
        await manager.waitUntilIdle()
        XCTAssertNil(page)
        XCTAssertEqual(Set(recorder.opened).count, 3)
        XCTAssertTrue(recorder.cleared.isEmpty)
        manager.goBack()
        await manager.waitUntilIdle()
        XCTAssertEqual(manager.currentPage as? Int, 1)
        manager.goBack()
        manager.goBack()
        await manager.waitUntilIdle()
        XCTAssertEqual(recorder.returned.count, 2)
        XCTAssertTrue(Set(recorder.opened).isDisjoint(with: recorder.returned))
        page = manager.currentPage as? Page
        XCTAssertNotNil(page)
        manager.unload(first)
        manager.destroyAllInstances()
        await manager.waitUntilIdle()
        XCTAssertEqual(recorder.cleared, [try XCTUnwrap(recorder.returned.last)])
        XCTAssertNil(page)
    }

    @MainActor
    func testRejectedAndNonVisualCommands() async throws {
        let recorder = Recorder()
        let manager = ModoraManager(types: [Service.self, SecondScreen.self], navigator: recorder)
        manager.start(Service.self)
        manager.shouldOpenRoute = { _ in
            false
        }
        manager.open(Visit(number: 3))
        await manager.waitUntilIdle()
        XCTAssertNotNil(manager.lastError)
        XCTAssertTrue(recorder.opened.isEmpty)
        manager.shouldOpenRoute = nil
        // 没有 home 内容的入口仍然激活，不能把 nil 页面误报为卸载。
        manager.open(try XCTUnwrap(manager.descriptor(for: SecondScreen.self)))
        manager.handleMemoryPressure()
        await manager.waitUntilIdle()
        XCTAssertNil(manager.currentPage)
        XCTAssertEqual(recorder.opened.count, 1)
        XCTAssertTrue(recorder.cleared.isEmpty)
        manager.resetSession()
        await manager.waitUntilIdle()
        XCTAssertEqual(recorder.cleared, recorder.opened)
    }

    @MainActor
    func testIndependentWindowsAndReentrantCleanup() async {
        let left = Recorder()
        let right = Recorder()
        let a = ModoraManager(types: [SecondScreen.self], navigator: left)
        let b = ModoraManager(types: [SecondScreen.self], navigator: right)
        a.connect(SceneContext())
        b.connect(SceneContext())
        left.inspect = { [weak a] change in
            if case .open = change {
                a?.disconnect()
            }
        }
        a.open(Visit(number: 1))
        b.open(Visit(number: 2))
        await a.waitUntilIdle()
        await b.waitUntilIdle()
        XCTAssertEqual(left.opened.count, 1)
        XCTAssertEqual(left.cleared, left.opened)
        XCTAssertEqual(right.opened.count, 1)
        XCTAssertTrue(right.cleared.isEmpty)
        XCTAssertEqual(b.currentPage as? Int, 2)
        b.destroyInstance(b.modules[0])
        await b.waitUntilIdle()
        XCTAssertEqual(right.cleared, right.opened)
    }
}

private final class RedirectOnEntry: SubApplication {
    static var onEnter: (() -> Void)?

    func subAppDidEnter() {
        Self.onEnter?()
    }
}

extension ModuleNavigatorTests {
    /// 进入回调发生在页面写入之后。如果业务立即结束会话，展示端只应清理上一页。
    @MainActor
    func testResetDuringEntryDoesNotExposeExpiredPage() async throws {
        let recorder = Recorder()
        let manager = ModoraManager(
            types: [FirstScreen.self, RedirectOnEntry.self],
            navigator: recorder
        )
        RedirectOnEntry.onEnter = { [weak manager] in
            manager?.resetSession()
        }
        defer {
            RedirectOnEntry.onEnter = nil
        }
        manager.open(try XCTUnwrap(manager.descriptor(for: FirstScreen.self)))
        manager.open(try XCTUnwrap(manager.descriptor(for: RedirectOnEntry.self)))
        await manager.waitUntilIdle()
        XCTAssertNil(manager.presentationID)
        XCTAssertEqual(recorder.opened.count, 1)
        XCTAssertEqual(recorder.cleared, recorder.opened)
    }
}

private struct BrokenVisit: ModuleRoute {}

private final class BrokenScreen: SubApplication {
    enum Failure: Error {
        case unavailable
    }

    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(BrokenVisit.self) { (_: BrokenScreen, _, _) -> Page in
                throw Failure.unavailable
            }
        ]
    }
}

extension ModuleNavigatorTests {
    /// 业务页面构建抛错时，管理器回滚依赖，宿主不应收到临时清空或新的展示事件。
    @MainActor
    func testFailedRouteKeepsVisiblePageAndHistory() async throws {
        let recorder = Recorder()
        let manager = ModoraManager(
            types: [FirstScreen.self, BrokenScreen.self],
            navigator: recorder
        )
        manager.open(try XCTUnwrap(manager.descriptor(for: FirstScreen.self)))
        await manager.waitUntilIdle()
        let page = try XCTUnwrap(manager.currentPage as? Page)
        let token = try XCTUnwrap(manager.presentationID)
        manager.open(BrokenVisit())
        await manager.waitUntilIdle()
        XCTAssertNotNil(manager.lastError)
        XCTAssertTrue((manager.currentPage as? Page) === page)
        XCTAssertFalse(manager.canGoBack)
        XCTAssertEqual(recorder.opened, [token])
        XCTAssertTrue(recorder.cleared.isEmpty)
        XCTAssertTrue(recorder.returned.isEmpty)
    }

    /// 注入临时导航器也应生效。窗口释放后管理器、导航器和当前页面一起释放。
    @MainActor
    func testWindowOwnsNavigationLifetime() async throws {
        weak var navigation: Recorder?
        weak var page: Page?
        do {
            let manager = ModoraManager(types: [FirstScreen.self], navigator: Recorder())
            manager.open(try XCTUnwrap(manager.descriptor(for: FirstScreen.self)))
            await manager.waitUntilIdle()
            navigation = manager.navigator as? Recorder
            page = manager.currentPage as? Page
            XCTAssertEqual(navigation?.opened.count, 1)
            XCTAssertNotNil(page)
        }
        XCTAssertNil(navigation)
        XCTAssertNil(page)
    }
}

extension ModuleNavigatorTests {
    @MainActor
    func testNativeDismissRestoresHistoryAsBack() async throws {
        let recorder = Recorder()
        let manager = ModoraManager(
            types: [FirstScreen.self, SecondScreen.self],
            navigator: recorder
        )
        manager.open(try XCTUnwrap(manager.descriptor(for: FirstScreen.self)))
        _ = try await manager.openAndWait(Visit(number: 1))
        manager.presentationDidDismiss(try XCTUnwrap(manager.presentationID))
        await manager.waitUntilIdle()
        XCTAssertTrue(manager.currentPage is Page)
        XCTAssertEqual(recorder.opened.count, 2)
        XCTAssertEqual(recorder.returned, [try XCTUnwrap(manager.presentationID)])
    }
}
