import ModoraCore
import ModoraService
import XCTest

private final class SessionMarker {}
private final class ApplicationMarker {}
private enum FactoryFailure: Error { case rejected }

@MainActor
private final class ReadProbe<T> {
    @Injected
    var required: T
    @OptionalInjected
    var optional: T?
    @LazyInjected(T.self)
    var deferred
}

/// 在主执行器上精确安排重置、取消与回滚，不借助 sleep 或固定队列延迟。
@MainActor
final class ServiceAuthorizationTests: XCTestCase {
    func testNewScopeCannotReadPreviousSessionBeforeResetDrains() async throws {
        var constructions = 0
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(SessionMarker.self, scope: .session) {
                    constructions += 1
                    return SessionMarker()
                }
            ]
        )
        let original = try await manager.service(SessionMarker.self)
        let old = try manager.withServiceScope { ReadProbe<SessionMarker>() }
        XCTAssertTrue(old.required === original)

        manager.resetSession()
        // 此处故意不让出主执行器。新凭据已签发，旧缓存尚未销毁。
        let fresh = try manager.withServiceScope { ReadProbe<SessionMarker>() }
        XCTAssertNil(old.optional)
        XCTAssertNil(fresh.optional)
        XCTAssertThrowsError(try fresh.$required.value())
        XCTAssertEqual(constructions, 1)

        await manager.waitUntilIdle()
        let current = try fresh.$required.value()
        XCTAssertFalse(current === original)
        XCTAssertTrue(fresh.optional === current)
        XCTAssertNil(old.optional)
        XCTAssertEqual(constructions, 2)
    }

    func testRolledBackTaskCannotRemoveReinstalledApplicationSource() async throws {
        weak var host: ModoraManager?
        var pending: Task<Void, Never>?
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(ApplicationMarker.self, scope: .application) { ApplicationMarker() },
                ServiceFactory(SessionMarker.self, scope: .application) {
                    () throws -> SessionMarker in
                    // 子任务继承失败事务的来源，恢复时签发同一管理器的新应用根也不能越权。
                    pending = Task { @MainActor in host?.removeApplicationServices() }
                    throw FactoryFailure.rejected
                }
            ]
        )
        host = manager
        try manager.installApplicationServices()
        defer { manager.removeApplicationServices() }
        let old = ReadProbe<ApplicationMarker>()
        let service = try old.$required.value()
        XCTAssertNil(ReadProbe<SessionMarker>().optional)
        let task = try XCTUnwrap(pending)
        manager.removeApplicationServices()
        try manager.installApplicationServices()
        let fresh = ReadProbe<ApplicationMarker>()
        await task.value
        XCTAssertNil(old.optional)
        XCTAssertTrue(fresh.optional === service)
        XCTAssertTrue(ReadProbe<ApplicationMarker>().optional === service)
    }

    func testDisconnectedHostCanReleaseApplicationSource() async throws {
        let manager = ModoraManager(types: [])
        let replacement = ModoraManager(types: [])
        manager.connect(SceneContext())
        await manager.waitUntilIdle()
        try manager.installApplicationServices()
        defer {
            manager.removeApplicationServices()
            replacement.removeApplicationServices()
        }
        manager.disconnect()
        await manager.waitUntilIdle()
        manager.removeApplicationServices()
        try replacement.installApplicationServices()
    }

    func testCancelledTaskCanReadCommittedCacheButCannotCreateOrLoad() async throws {
        var creations = 0
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(SessionMarker.self, scope: .session) { SessionMarker() },
                ServiceFactory(ApplicationMarker.self, scope: .application) {
                    creations += 1
                    return ApplicationMarker()
                }
            ]
        )
        let warmed = try await manager.service(SessionMarker.self)
        let hit = try manager.withServiceScope { ReadProbe<SessionMarker>() }
        let miss = try manager.withServiceScope { ReadProbe<ApplicationMarker>() }
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            // 先验证投影，回归时不让必选属性的前置条件中断整个测试进程。
            guard (try? hit.$required.value()) === warmed else {
                return XCTFail("清理代码必须能读取仍有效的缓存")
            }
            XCTAssertTrue(hit.required === warmed)
            XCTAssertTrue(hit.optional === warmed)
            XCTAssertThrowsError(try miss.$required.value()) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertNil(miss.optional)
            do {
                _ = try await hit.deferred.value
                XCTFail("取消后不能发起异步请求")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
        }
        try await task.value
        XCTAssertEqual(creations, 0)
        XCTAssertNotNil(miss.optional)
        XCTAssertEqual(creations, 1)
    }

    func testCancellationInsideSynchronousFactoryRollsBackBeforeCommit() async throws {
        weak var temporary: SessionMarker?
        var creations = 0
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(SessionMarker.self, scope: .session) {
                    creations += 1
                    let value = SessionMarker()
                    temporary = value
                    if creations == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                    return value
                }
            ]
        )
        let probe = try manager.withServiceScope { ReadProbe<SessionMarker>() }
        await Task { @MainActor in
            XCTAssertNil(probe.optional)
        }.value
        XCTAssertNil(temporary)
        XCTAssertNotNil(probe.optional)
        XCTAssertEqual(creations, 2)
    }
}
