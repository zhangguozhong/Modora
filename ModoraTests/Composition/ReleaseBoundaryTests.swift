import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

private final class Recovery: BizModule {}
private final class Producer: BizModule {
    static weak var manager: ModoraManager?
    static var prepareBody: (@MainActor (ModoraManager) throws -> Void)?
    static var destroyBody: (@MainActor (ModoraManager) -> Void)?
    func prepare() async throws {
        if let manager = Self.manager {
            try Self.prepareBody?(manager)
        }
    }
    func moduleWillDestroy() {
        if let manager = Self.manager {
            Self.destroyBody?(manager)
        }
    }
}
private final class OriginalPage: SubApplication {
    static var trace = [String]()
    func home(_ router: ModuleRouter) -> String {
        "original"
    }
    func subAppWillExit() {
        Self.trace.append("will")
    }
    func subAppDidExit() {
        Self.trace.append("did")
    }
}
private final class CancelledPage: SubApplication, SubApplicationEntryValidating {
    func home(_ router: ModuleRouter) -> String {
        "candidate"
    }
    func validateEntry() async throws {
        if let manager = Producer.manager, let item = manager.descriptor(for: Self.self) {
            manager.unload(item)
        }
    }
}
private final class Leaf {}
private final class Parent {
    let leaf: Leaf
    init(_ leaf: Leaf) {
        self.leaf = leaf
    }
}

/// 全部通过公开 API 驱动，模拟宿主、模块、事件完成回调三种不同来源。
@MainActor
final class ReleaseBoundaryTests: XCTestCase {
    private func makeManager() -> ModoraManager {
        Producer.prepareBody = nil
        Producer.destroyBody = nil
        let manager = ModoraManager(
            types: [Producer.self, Recovery.self, OriginalPage.self, CancelledPage.self],
            configuration: .init(diagnostics: .init(isEnabled: false))
        )
        Producer.manager = manager
        return manager
    }

    func testFailedPreparationCannotMutateOtherModules() async throws {
        let m = makeManager()
        let recovery = try XCTUnwrap(m.descriptor(for: Recovery.self))
        Producer.prepareBody = {
            $0.setPaused(true)
            $0.unload(recovery)
            throw CancellationError()
        }
        m.start(Producer.self)
        await m.waitUntilIdle()
        XCTAssertFalse(m.isPaused)
        XCTAssertFalse(m.disabledModuleIDs.contains(recovery.id))
        // 宿主命令不属于失败事务。
        m.unload(recovery)
        await m.waitUntilIdle()
        XCTAssertTrue(m.disabledModuleIDs.contains(recovery.id))
    }

    func testHostCanRecoverAfterFailure() async {
        let m = makeManager()
        m.onDiagnostic = { [weak m] _ in
            m?.start(Recovery.self)
        }
        Producer.prepareBody = { _ in
            throw CancellationError()
        }
        m.start(Producer.self)
        await m.waitUntilIdle()
        XCTAssertNotNil(m.instances[ObjectIdentifier(Recovery.self)])
    }

    func testCancelledEventCannotRestartWork() async {
        let m = makeManager()
        var results = [EventResult]()
        Producer.prepareBody = { manager in
            manager.send(.remoteNotification([:])) { result in
                results.append(result)
                manager.start(Recovery.self)
            }
            throw CancellationError()
        }
        m.start(Producer.self)
        await m.waitUntilIdle()
        XCTAssertEqual(results, [.cancelled])
        XCTAssertTrue(m.instances.isEmpty)
    }

    func testResetCleanupCannotResurrectSession() async {
        let m = makeManager()
        m.connect(SceneContext())
        Producer.destroyBody = {
            $0.start(Recovery.self)
        }
        m.start(Producer.self)
        await m.waitUntilIdle()
        XCTAssertEqual(m.instances.count, 1)
        m.resetSession()
        await m.waitForCleanup()
        XCTAssertTrue(m.instances.isEmpty)
    }

    /// 用 AsyncStream 锁定子任务实际写入的时机，避免依赖调度优先级或 sleep。
    private func checkStaleTask(scene: Bool, replace: Bool) async throws {
        let m = makeManager()
        if scene {
            m.connect(SceneContext())
        }
        var signal: AsyncStream<Void>.Continuation?
        let stream = AsyncStream<Void> {
            signal = $0
        }
        var child: Task<Void, Never>?
        Producer.prepareBody = { manager in
            child = Task { @MainActor in
                for await _ in stream {
                    manager.start(Recovery.self)
                }
            }
        }
        m.start(Producer.self)
        await m.waitUntilIdle()
        let task = try XCTUnwrap(child)
        Producer.prepareBody = nil
        if replace {
            let item = try XCTUnwrap(m.descriptor(for: Producer.self))
            m.unload(item)
            m.enable(item)
            m.start(Producer.self)
        } else {
            m.resetSession()
        }
        await m.waitUntilIdle()
        signal?.yield(())
        signal?.finish()
        await task.value
        await m.waitUntilIdle()
        XCTAssertNil(m.instances[ObjectIdentifier(Recovery.self)])
        if replace {
            XCTAssertNotNil(m.instances[ObjectIdentifier(Producer.self)])
        }
        m.start(Recovery.self)
        await m.waitUntilIdle()
        XCTAssertNotNil(m.instances[ObjectIdentifier(Recovery.self)])
    }

    func testResetRejectsTasksWithAndWithoutScene() async throws {
        try await checkStaleTask(scene: false, replace: false)
        try await checkStaleTask(scene: true, replace: false)
    }

    func testReloadDoesNotRestoreOldTaskPermission() async throws {
        try await checkStaleTask(scene: true, replace: true)
    }

    func testCancelledEntryDoesNotAnnounceExit() async throws {
        let m = makeManager()
        OriginalPage.trace = []
        m.open(try XCTUnwrap(m.descriptor(for: OriginalPage.self)))
        await m.waitUntilIdle()
        m.open(try XCTUnwrap(m.descriptor(for: CancelledPage.self)))
        await m.waitUntilIdle()
        XCTAssertEqual(m.currentPage as? String, "original")
        XCTAssertTrue(OriginalPage.trace.isEmpty)
        m.resetSession()
        await m.waitUntilIdle()
        XCTAssertEqual(OriginalPage.trace, ["will", "did"])
    }

    func testSharedParentProtectsChildUntilLastWindowReleases() async throws {
        let context = ApplicationContext()
        let factories = [
            ServiceFactory(Leaf.self, scope: .application) {
                Leaf()
            },
            ServiceFactory(Parent.self, scope: .application) { c in
                Parent(try c.resolve(Leaf.self))
            }
        ]
        func window() -> ModoraManager {
            ModoraManager(types: [], services: factories, applicationContext: context)
        }
        let a = window(), b = window()
        weak var weakLeaf: Leaf?
        do {
            let p = try await a.service(Parent.self)
            let q = try await b.service(Parent.self)
            XCTAssertTrue(p === q)
            weakLeaf = p.leaf
            a.destroyAllInstances()
            await a.waitUntilIdle()
            context.releaseUnusedServices()
            let leaf = try await b.service(Leaf.self)
            XCTAssertTrue(q.leaf === leaf)
        }
        b.destroyAllInstances()
        await b.waitUntilIdle()
        context.releaseUnusedServices()
        XCTAssertNil(weakLeaf)
    }

    /// 同一个通知由多个窗口提交。失败窗口仍要结算，但不能借用接管窗口的身份。
    func testNotificationHandoffRestoresEachSubmitter() async {
        let context = ApplicationContext()
        let first = ModoraManager(
            types: [Producer.self, Recovery.self],
            applicationContext: context
        )
        let second = ModoraManager(types: [Recovery.self], applicationContext: context)
        Producer.manager = first
        Producer.destroyBody = nil
        let date = Date()
        let id = UUID().uuidString
        var calls = 0
        Producer.prepareBody = { owner in
            for manager in [owner, second] {
                manager.receiveNotificationResponse(
                    requestID: id,
                    deliveredAt: date,
                    action: "open",
                    payload: [:]
                ) { _ in
                    calls += 1
                    manager.start(Recovery.self)
                }
            }
            throw CancellationError()
        }
        defer {
            Producer.prepareBody = nil
        }
        first.start(Producer.self)
        await first.waitUntilIdle()
        await second.waitUntilIdle()
        await first.waitUntilIdle()
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(first.instances.isEmpty)
        XCTAssertNotNil(second.instances[ObjectIdentifier(Recovery.self)])
    }

    /// 权限检查不能误删来自成功事务的业务命令。失败时也要保留宿主此前禁用的入口。
    func testCommittedChangesAndFailedEnable() async throws {
        let m = makeManager()
        let target = try XCTUnwrap(m.descriptor(for: Recovery.self))
        Producer.prepareBody = { manager in
            manager.setPaused(true)
            manager.unload(target)
        }
        m.start(Producer.self)
        await m.waitUntilIdle()
        XCTAssertTrue(m.isPaused)
        XCTAssertTrue(m.disabledModuleIDs.contains(target.id))
        m.resetSession()
        await m.waitUntilIdle()
        Producer.prepareBody = { manager in
            manager.enable(target)
            manager.setPaused(false)
            throw CancellationError()
        }
        m.start(Producer.self)
        await m.waitUntilIdle()
        XCTAssertTrue(m.isPaused)
        XCTAssertTrue(m.disabledModuleIDs.contains(target.id))
    }

    /// 销毁已经提交的实例是业务变更。失败事务不能借此破坏现有消费者。
    func testFailedDestroyPreservesInstance() async throws {
        let m = makeManager()
        m.start(Recovery.self)
        await m.waitUntilIdle()
        let item = try XCTUnwrap(m.descriptor(for: Recovery.self))
        let original = try XCTUnwrap(m.instances[item.id])
        Producer.prepareBody = { manager in
            manager.destroyInstance(item)
            throw CancellationError()
        }
        m.start(Producer.self)
        await m.waitUntilIdle()
        XCTAssertTrue(m.instances[item.id] === original)
    }
}
