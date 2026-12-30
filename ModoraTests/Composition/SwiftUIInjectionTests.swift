import SwiftUI
@testable import ModoraSwiftUI
import XCTest

@Service(scope: .session)
private final class WindowService {}

/// 直接声明包装器，不通过宏或手写 ServiceInjectable 协议完成绑定。
@MainActor
private struct WindowCard: View {
    @Injected
    var service: WindowService

    var body: some View {
        Text(String(describing: ObjectIdentifier(service)))
    }
}

@MainActor
final class SwiftUIInjectionTests: XCTestCase {
    func testEachIdentityBuildsOnceAndKeepsItsOwnWrappers() async throws {
        let left = ModoraManager(types: [WindowService.self])
        let right = ModoraManager(types: [WindowService.self])
        let first = InjectionLoad<WindowCard>()
        let second = InjectionLoad<WindowCard>()
        var builds = 0
        let build = {
            builds += 1
            return WindowCard()
        }
        let identity = InjectionIdentity(left)
        await first.load(left, identity: identity, build: build)
        await first.load(left, identity: identity, build: build)
        await second.load(right, identity: InjectionIdentity(right), build: build)
        XCTAssertEqual(builds, 2)
        let a = try XCTUnwrap(first.result).get().value
        let b = try XCTUnwrap(second.result).get().value
        XCTAssertFalse(a.$service === b.$service)
        XCTAssertFalse(try a.$service.value() === b.$service.value())
        left.resetSession()
        XCTAssertNotEqual(identity, InjectionIdentity(left))
        await left.waitForCleanup()
        XCTAssertThrowsError(try a.$service.value())
        XCTAssertNoThrow(try b.$service.value())
    }

    func testCancelledAppearanceCanRetry() async throws {
        let manager = ModoraManager(types: [WindowService.self])
        let identity = InjectionIdentity(manager)
        let state = InjectionLoad<WindowCard>()
        let task = Task { @MainActor in
            await state.load(manager, identity: identity) {
                XCTFail("已取消的任务不能触发构建")
                return WindowCard()
            }
        }
        task.cancel()
        await task.value
        XCTAssertNil(state.result)
        await state.load(manager, identity: identity) { WindowCard() }
        XCTAssertTrue(try XCTUnwrap(state.result).get().isValid)
    }

    func testStaleIdentityNeverRunsFactoryAndMissingServiceFails() async {
        let old = ModoraManager(types: [])
        let current = ModoraManager(types: [])
        let state = InjectionLoad<WindowCard>()
        await state.load(current, identity: InjectionIdentity(old)) {
            XCTFail("来自旧窗口的任务不应构建新窗口的内容")
            return WindowCard()
        }
        XCTAssertNil(state.result)
        let identity = InjectionIdentity(current)
        current.resetSession()
        await state.load(current, identity: identity) {
            XCTFail("旧会话的任务不应重新启动服务")
            return WindowCard()
        }
        XCTAssertNil(state.result)
        await state.load(current, identity: InjectionIdentity(current)) { WindowCard() }
        guard case .failure? = state.result else {
            return XCTFail("缺少必选服务时只能展示失败占位视图")
        }
    }
}

extension SwiftUIInjectionTests {
    func testReconnectClearsDisconnectedFailureIdentity() async throws {
        let manager = ModoraManager(types: [WindowService.self])
        manager.attachScene(SceneContext(id: "window"))
        await manager.waitUntilIdle()
        manager.disconnect()
        await manager.waitUntilIdle()
        let disconnected = InjectionIdentity(manager)
        manager.attachScene(SceneContext(id: "window"))
        await manager.waitUntilIdle()
        XCTAssertNotEqual(disconnected, InjectionIdentity(manager))
    }
}
