import Foundation
import ModoraModule
import ModoraRouter
import XCTest

private struct Single: CallbackRoute {
    typealias Callbacks = (String) -> Void
}

@MainActor
private final class WindowApp: SubApplication {
    static var onEnter: (() -> Void)?
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Pick.self) { (_: WindowApp, _, router) in router },
            ModuleDestination(Single.self) { (_: WindowApp, _, router) in router }
        ]
    }
    func subAppDidEnter() { Self.onEnter?() }
}
@MainActor
private final class Observer: ModuleNavigator {
    var count = 0
    func navigate(_ change: ModuleNavigation) {
        if let router = change.presentation?.page as? ModuleRouter {
            count += 1
            XCTAssertTrue(!router.emit(Single.self, value: "early"))
        }
    }
}
/// 发布与交付可以跨越前后台切换，覆盖取消、恢复、超时和回调内同步重置。
@MainActor
final class CallbackDeliveryTests: XCTestCase {
    func testDeliveryAndReentrantCancellation() async throws {
        for mode in 0...2 {
            var config = ModoraConfiguration(navigation: .init(timing: .whenActive))
            config.timeout.navigationDeferral = 0.1
            let observer = Observer()
            let manager = ModoraManager(
                types: [WindowApp.self],
                configuration: config,
                navigator: observer
            )
            manager.connect(SceneContext())
            manager.transition(to: .foregroundActive)
            WindowApp.onEnter = { manager.transition(to: .background) }
            var log = [String]()
            weak var weakProbe: NSObject?
            func submit() -> NavigationRequest {
                let object = NSObject()
                weakProbe = object
                return manager.open(Single()) { v in
                    log.append(v)
                    withExtendedLifetime(object) {}
                }
            }
            let request = submit()
            await manager.waitUntilIdle()
            let router = try XCTUnwrap(manager.currentRouter)
            XCTAssertTrue(
                !request.isFinished && !router.emit(Single.self, value: "pre")
                    && observer.count == 0
            )
            if mode == 0 { request.cancel() }
            if mode == 1 { manager.transition(to: .foregroundActive) }
            do {
                _ = try await request.value()
                XCTAssertTrue(mode == 1 && router.emit(Single.self, value: "OK") && log == ["OK"])
                request.cancel()
            } catch is CancellationError { XCTAssertTrue(mode == 0) } catch RequestFailure
                .activationTimeout
            { XCTAssertTrue(mode == 2) }
            XCTAssertTrue(weakProbe == nil && !router.emit(Single.self, value: "post"))
            manager.transition(to: .foregroundActive)
            await manager.waitUntilIdle()
            XCTAssertTrue(!router.emit(Single.self, value: "late"))
            WindowApp.onEnter = nil

        }
        let manager = ModoraManager(types: [WindowApp.self])
        var receipt: NavigationRequest?
        receipt = manager.open(Single()) { _ in
            receipt?.cancel()
            manager.resetSession()
        }
        _ = try await receipt!.value()
        let router = try XCTUnwrap(manager.currentRouter)
        XCTAssertTrue(router.emit(Single.self, value: "1") && !router.emit(Single.self, value: "2"))
        await manager.waitUntilIdle()
        XCTAssertTrue(manager.currentPage == nil)

    }
}

private struct Pick: ResultRoute { typealias Result = String }

extension CallbackDeliveryTests {
    /// 交付前请求已从调度器移交页面，超时后旧页面不能再宣称成功返回业务结果。
    func testFailedDeliveryRemovesPublishedResult() async throws {
        var config = ModoraConfiguration(navigation: .init(timing: .whenActive))
        config.timeout.navigationDeferral = 0.1
        let manager = ModoraManager(
            types: [WindowApp.self],
            configuration: config,
            navigator: Observer()
        )
        manager.connect(SceneContext())
        manager.transition(to: .foregroundActive)
        WindowApp.onEnter = { manager.transition(to: .background) }
        defer { WindowApp.onEnter = nil }
        do {
            _ = try await manager.openForResult(Pick())
            XCTFail("未交付的页面不能完成交互")
        } catch RequestFailure.activationTimeout {}
        let router = try XCTUnwrap(manager.currentRouter)
        XCTAssertFalse(router.finish(Pick.self, returning: "late"))
    }

    /// 两个窗口打开完全相同的路由。卸载 A 时，即使保留请求句柄也要释放闭包，B 仍然可用。
    func testSameContractAcrossWindowsAndUnload() async throws {
        let first = ModoraManager(types: [WindowApp.self])
        let second = ModoraManager(types: [WindowApp.self])
        var messages = [String]()
        weak var retained: NSObject?
        func open() -> NavigationRequest {
            let object = NSObject()
            retained = object
            return first.open(Single()) { value in
                withExtendedLifetime(object) { messages.append(value) }
            }
        }
        let request = open()
        _ = try await request.value()
        let old = try XCTUnwrap(first.currentRouter)
        _ = try await second.open(Single()) { text in
            messages.append(text)
            XCTAssertFalse(old.emit(Single.self, value: "cross"))
        }.value()
        let active = try XCTUnwrap(second.currentRouter)
        XCTAssertTrue(active.emit(Single.self, value: "B"))
        XCTAssertTrue(old.emit(Single.self, value: "A"))
        first.unload(try XCTUnwrap(first.descriptor(for: WindowApp.self)), policy: .cascade)
        await first.waitUntilIdle()
        XCTAssertNil(retained)
        XCTAssertFalse(old.emit(Single.self, value: "late"))
        XCTAssertTrue(active.emit(Single.self, value: "B2"))
        XCTAssertEqual(messages, ["B", "A", "B2"])
        withExtendedLifetime(request) {}
    }
}

/// 在闭包最后一个引用被释放时同步回调，模拟业务析构触发第二次导航或退出登录。
private final class CancellationProbe {
    let action: @MainActor @Sendable () -> Void
    init(_ action: @escaping @MainActor @Sendable () -> Void) {
        self.action = action
    }
    deinit {
        MainActor.assumeIsolated { action() }
    }
}

extension CallbackDeliveryTests {
    func testReplacementCannotReviveCancelledOrExpiredRequest() async throws {
        for reset in [false, true] {
            let manager = ModoraManager(
                types: [WindowApp.self],
                configuration: .init(navigation: .init(timing: .whenActive))
            )
            manager.connect(SceneContext())
            manager.transition(to: .background)
            await manager.waitUntilIdle()
            var next: NavigationRequest?
            func submitFirst() {
                let probe = CancellationProbe {
                    if reset {
                        manager.resetSession()
                    } else {
                        next?.cancel()
                    }
                }
                manager.open(Single()) { _ in withExtendedLifetime(probe) {} }
            }
            submitFirst()
            await manager.waitUntilIdle()
            next = manager.open(Single()) { _ in XCTFail("已取消的回调") }
            await manager.waitUntilIdle()
            manager.transition(to: .foregroundActive)
            await manager.waitUntilIdle()
            let request = try XCTUnwrap(next)
            guard request.isFinished else { return XCTFail("重入取消后不应悬挂") }
            let receipt = try? await request.value()
            XCTAssertNil(receipt)
            XCTAssertNil(manager.currentPage)
        }
    }

    func testResetCleanupCannotOpenInNewSession() async throws {
        let manager = ModoraManager(types: [WindowApp.self])
        var rejected: NavigationRequest?
        func submit() {
            let probe = CancellationProbe {
                rejected = manager.open(Single()) { _ in XCTFail("清理期间不应允许新请求") }
            }
            manager.open(Single()) { _ in withExtendedLifetime(probe) {} }
        }
        submit()
        manager.resetSession()
        let attempt = try XCTUnwrap(rejected)
        XCTAssertTrue(attempt.isFinished)
        await manager.waitUntilIdle()
        let receipt = try? await attempt.value()
        XCTAssertNil(receipt)
    }
}
