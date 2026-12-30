import Foundation
@testable import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest
import Combine

private final class Token: NSObject, RouteScopeObject {}
private final class SceneValue {}
private final class SharedRoot: NSObject, RouteScopeObject {}
@MainActor
private final class CachedChild: ServiceInjectable {
    @Injected
    var value: SceneValue

    // 已缓存的子对象由页面持有。手写钩子不得让包装器反向持有页面租约。
    func modoraInject(_ context: InjectionContext) throws {
        try _value.bind(to: context)
    }
}
private struct NestedRequest: TypedRoute {
    typealias Output = Token
}
private struct InvalidSharedRequest: TypedRoute {
    typealias Output = SharedRoot
}
private struct DynamicWrite: ActionRoute {
    static var requiredServices: [Any.Type] {
        [Client.self]
    }
    let execute: @MainActor (RouteContext) throws -> Void
}

@MainActor
private protocol Client: AnyObject {
    var ready: Bool {
        get
    }
}
@BizModule
private final class Backend: BizModule, Client {
    static var provides: [Any.Type] {
        [Client.self]
    }
    static var factories: [ServiceFactory] {
        [
            ServiceFactory(SharedRoot.self, scope: .scene) {
                SharedRoot()
            },
            ServiceFactory(CachedChild.self, scope: .page) {
                CachedChild()
            },
            ServiceFactory(Token.self, scope: .page) {
                Token()
            },
            ServiceFactory(SceneValue.self, scope: .scene) {
                SceneValue()
            }
        ]
    }
    static var fail = false
    static var suspend = false
    static var started = false
    var ready = false
    func prepare() async throws {
        Self.started = true
        if Self.suspend {
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        if Self.fail {
            throw CancellationError()
        }
        ready = true
    }
}

@MainActor
private final class Component: NSObject, RouteScopeObject {
    @Injected
    var api: any Client
    @LazyInjected(SceneValue.self)
    var later
    @Injected
    var router: ModuleRouter
}

private struct GetCard: TypedRoute {
    typealias Output = Component
}
private struct GetToken: TypedRoute {
    typealias Output = Token
    let existing: Token?
    let release: @MainActor () -> Void
}
private struct Write: ActionRoute {
    let run: @MainActor (Bool) -> Void
}
@RouteProvider
private enum Endpoints {
    @Route
    static func nested(_ request: NestedRequest, context: RouteContext) throws -> Token {
        _ = try context.bind(context.resolve(CachedChild.self))
        return Token()
    }

    @Route
    static func shared(_ request: InvalidSharedRequest, context: RouteContext) throws -> SharedRoot
    {
        try context.resolve(SharedRoot.self)
    }

    @Route
    static func dynamic(_ request: DynamicWrite, context: RouteContext) throws {
        try request.execute(context)
    }

    @Route
    static func make(_ request: GetCard) -> Component {
        Component()
    }

    @Route
    static func token(_ request: GetToken, context: RouteContext) throws -> Token {
        try context.onRelease(request.release)
        if let existing = request.existing {
            return existing
        }
        return try context.resolve(Token.self)
    }

    @Route
    static func write(_ request: Write, context: RouteContext) throws {
        let service = try context.resolve(Client.self)
        request.run(service.ready)
    }
}

final class RouteIsolationTests: XCTestCase {
    @MainActor
    private func make() -> ModoraManager {
        ModoraManager(types: [Endpoints.self, Backend.self])
    }

    @MainActor
    func testDisconnectAndDirectReplacementInvalidateBothFormsOfService() async throws {
        for direct in [true, false] {
            let m = make()
            m.connect(SceneContext())
            let cold = try await m.resolve(GetCard())
            let warm = try await m.resolve(GetCard())
            let previous = try await warm.later.value
            if !direct {
                m.disconnect()
                await m.waitUntilIdle()
                XCTAssertThrowsError(try cold.$api.value())
            }
            m.connect(SceneContext())
            let fresh = try await m.resolve(GetCard())
            let value = try await fresh.later.value
            XCTAssertFalse(value === previous)
            for old in [cold, warm] {
                XCTAssertThrowsError(try old.$api.value())
                do {
                    _ = try await old.later.value
                    XCTFail("旧窗口依赖必须失效")
                } catch ModoraError.injectionEnded {}
            }
        }
    }

    @MainActor
    func testPageFactoryDoesNotOwnReturnedRoot() async throws {
        let m = make()
        var released = 0
        weak var weakToken: Token?
        do {
            let token = try await m.resolve(
                GetToken(existing: nil) {
                    released += 1
                }
            )
            weakToken = token
        }
        await m.waitUntilIdle()
        XCTAssertNil(weakToken)
        XCTAssertEqual(released, 1)
        let source = try XCTUnwrap(m.descriptor(for: Backend.self))
        m.unload(source)
        await m.waitUntilIdle()
        XCTAssertTrue(m.disabledModuleIDs.contains(source.id))
    }

    @MainActor
    func testSameRootCanRebindAfterResetAndIsolatedFromOtherWindow() async throws {
        let m = make()
        let other = make()
        let token = Token()
        let request = GetToken(existing: token) {}
        _ = try await m.resolve(request)
        do {
            _ = try await other.resolve(request)
            XCTFail("禁止覆盖另一窗口的绑定")
        } catch ModoraError.alreadyBound {}
        m.resetSession()
        await m.waitUntilIdle()
        let rebound = try await other.resolve(request)
        XCTAssertTrue(rebound === token)
    }

    @MainActor
    func testCurrentPageDoesNotDisableUnrelatedSibling() async throws {
        let m = make()
        var releases = 0
        let token = try await m.resolve(
            GetToken(existing: Token()) {
                releases += 1
            }
        )
        m.open(GetCard())
        await m.waitUntilIdle()
        let group = try XCTUnwrap(m.descriptor(for: Endpoints.self))
        m.unload(try XCTUnwrap(m.descriptor(for: Backend.self)), policy: .cascade)
        await m.waitUntilIdle()
        XCTAssertNil(m.currentPage)
        XCTAssertFalse(m.disabledModuleIDs.contains(group.id))
        XCTAssertEqual(releases, 0)
        withExtendedLifetime(token) {}
    }

    @MainActor
    func testActionColdAndWarmAndFailedPreparation() async throws {
        let m = make()
        var effects: [Bool] = []
        let write = Write {
            effects.append($0)
        }
        try await m.perform(write)
        try await m.perform(write)
        Backend.fail = true
        defer {
            Backend.fail = false
        }
        do {
            try await make().perform(write)
            XCTFail("准备失败应中止执行")
        } catch {}
        XCTAssertEqual(effects, [true, true])
    }

    @MainActor
    func testCancellationInterruptsOwnPreparation() async throws {
        let m = make()
        Backend.started = false
        Backend.suspend = true
        defer {
            Backend.suspend = false
        }
        let task = Task {
            try await m.resolve(GetCard())
        }
        for _ in 0..<1000 where !Backend.started {
            await Task.yield()
        }
        XCTAssertTrue(Backend.started)
        task.cancel()
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            _ = try await task.value
            XCTFail("取消后不能提交")
        } catch is CancellationError {}
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - start, 800_000_000)
        Backend.suspend = false
        let next = try await m.resolve(GetCard())
        XCTAssertTrue(next.api.ready)
    }
}

extension RouteIsolationTests {
    /// 整个窗口被释放也必须撤销外部持有的对象绑定，不应要求宿主先手动 reset。
    @MainActor
    func testDroppingManagerReleasesSurvivingComponent() async throws {
        var m: ModoraManager? = make()
        weak var owner: ModoraManager?
        owner = m
        let component = try await XCTUnwrap(m).resolve(GetCard())
        await m?.waitUntilIdle()
        m = nil
        for _ in 0..<100 where (try? component.$api.value()) != nil {
            await Task.yield()
        }
        XCTAssertNil(owner)
        XCTAssertThrowsError(try component.$api.value())
    }

    @MainActor
    func testBulkReleaseAndPressurePreserveLiveReferences() async throws {
        let m = make()
        var survivors: [Token] = []
        var total = 0
        for _ in 0..<1000 {
            survivors.append(
                try await m.resolve(
                    GetToken(existing: nil) {
                        total += 1
                    }
                )
            )
        }
        survivors.removeLast(900)
        m.handleMemoryPressure()
        await m.waitUntilIdle()
        XCTAssertEqual(total, 900)
        let source = try XCTUnwrap(m.descriptor(for: Backend.self))
        m.unload(source)
        await m.waitUntilIdle()
        XCTAssertFalse(m.disabledModuleIDs.contains(source.id))
        survivors.removeAll()
        m.unload(source)
        await m.waitUntilIdle()
        XCTAssertTrue(m.disabledModuleIDs.contains(source.id))
        XCTAssertEqual(total, 1000)
    }
}

extension RouteIsolationTests {
    @MainActor
    func testCachedChildDoesNotRetainScopeAndSharedRootRejected() async throws {
        let m = make()
        do {
            _ = try await m.resolve(InvalidSharedRequest())
            XCTFail("不能把场景共享对象绑定为独占组件")
        } catch ModoraError.lifetimeMismatch {}
        _ = try await m.resolve(NestedRequest())
        await m.waitUntilIdle()
        XCTAssertTrue(m.instances.isEmpty)
    }

    @MainActor
    func testIndirectActionPreparation() async throws {
        let m = make()
        var ready = false
        try await m.perform(
            DynamicWrite { context in
                ready = try context.resolve(Client.self).ready
            }
        )
        XCTAssertTrue(ready)
    }

    @MainActor
    func testCancelQueuedRequestDoesNotCancelActiveRequest() async throws {
        let m = make()
        Backend.started = false
        Backend.suspend = true
        defer {
            Backend.suspend = false
        }
        let first = Task {
            try await m.resolve(GetCard())
        }
        for _ in 0..<1000 where !Backend.started {
            await Task.yield()
        }
        XCTAssertTrue(Backend.started)
        let next = Task {
            try await m.resolve(NestedRequest())
        }
        await Task.yield()
        next.cancel()
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            _ = try await next.value
            XCTFail("已取消的排队请求不能发布结果")
        } catch is CancellationError {}
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - start, 800_000_000)
        first.cancel()
        _ = try? await first.value
        await m.waitUntilIdle()
        XCTAssertTrue(m.instances.isEmpty)
    }
}

extension RouteIsolationTests {
    /// 卸载分析必须只读。既不能提前退出页面，也不能提前使同组的其他组件失效。
    @MainActor
    func testPlanningDoesNotPublishOrRelease() async throws {
        let m = make()
        let component = try await m.resolve(GetCard())
        m.open(GetCard())
        await m.waitUntilIdle()
        let original = m.presentationID
        let backend = try XCTUnwrap(m.descriptor(for: Backend.self))
        var notifications = 0
        let observation = m.objectWillChange.sink {
            notifications += 1
        }
        defer {
            observation.cancel()
        }
        XCTAssertThrowsError(try m.makeUnloadPlan(for: backend, policy: .safe).get())
        let plan = try m.makeUnloadPlan(for: backend, policy: .cascade).get()
        XCTAssertEqual(plan.scopes.count, 1)
        XCTAssertEqual(plan.disabled, [backend.id])
        XCTAssertEqual(plan.exitingPage?.id, m.activeModuleID)
        XCTAssertEqual(original, m.presentationID)
        XCTAssertTrue(try component.$api.value().ready)
        XCTAssertEqual(notifications, 0)
    }

    /// 释放通知来自任意线程。并发析构、会话重置和内存压力只能结算各自的访问一次。
    @MainActor
    func testReleaseRaceAndWindowReuse() async throws {
        let m = make()
        let other = make()
        let held = try await other.resolve(GetCard())
        for _ in 0..<25 {
            m.connect(SceneContext())
            var ids = Set<Int>()
            var batch = [Token]()
            for i in 0..<40 {
                batch.append(
                    try await m.resolve(
                        GetToken(existing: nil) {
                            XCTAssertTrue(ids.insert(i).inserted)
                        }
                    )
                )
            }
            let release = Task.detached { [transfer = ReleaseBatch(batch)] in
                transfer.clear()
            }
            batch.removeAll()
            m.handleMemoryPressure()
            m.resetSession()
            await release.value
            m.disconnect()
            await m.waitUntilIdle()
            XCTAssertEqual(ids.count, 40)
            XCTAssertTrue(m.resourceScopes.isEmpty)
            XCTAssertFalse(m.resourceScopes.protects(ObjectIdentifier(Backend.self)))
            XCTAssertTrue(m.dependencies.graph.providers.isEmpty)
            XCTAssertTrue(m.dependencies.graph.consumers.isEmpty)
            XCTAssertTrue(try held.$api.value().ready)
        }
    }

    /// 业务直接订阅原管理器上的两个投影，验证拆分后仍能观察实例发布和销毁。
    @MainActor
    func testPublishedStorageCompatibility() async throws {
        let m = make()
        let id = ObjectIdentifier(Backend.self)
        var states = [ModuleState]()
        var presence = [Bool]()
        let a = m.$moduleStates.sink {
            if let value = $0[id] {
                states.append(value)
            }
        }
        let b = m.$instances.sink {
            presence.append($0[id] != nil)
        }
        defer {
            a.cancel()
            b.cancel()
        }
        let card = try await m.resolve(GetCard())
        XCTAssertTrue(try card.$api.value().ready)
        m.unload(try XCTUnwrap(m.descriptor(for: Backend.self)), policy: .cascade)
        await m.waitUntilIdle()
        XCTAssertTrue(states.contains(.ready))
        XCTAssertEqual(states.last, .disabled)
        XCTAssertTrue(presence.contains(true))
        XCTAssertEqual(presence.last, false)
        XCTAssertThrowsError(try card.$api.value())
    }
}

/// 测试专用的单次所有权移交。后台任务只丢弃引用，不在后台读取组件属性。
private final class ReleaseBatch: @unchecked Sendable {
    private var tokens: [Token]
    init(_ tokens: [Token]) {
        self.tokens = tokens
    }
    func clear() {
        tokens.removeAll()
    }
}
