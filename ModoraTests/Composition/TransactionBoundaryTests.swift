import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

private final class Backend: BizModule {
    static var starts = 0
    var destroyed = false
    static var provides: [Any.Type] {
        [Backend.self]
    }
    func prepare() async throws {
        Self.starts += 1
        if Self.starts == 1 {
            throw CancellationError()
        }
    }
    func moduleWillDestroy() {
        destroyed = true
    }
}
private final class Existing {}
private final class Intermediate {
    let backend: Backend
    init(_ backend: Backend) {
        self.backend = backend
    }
}
private final class Wrapper {
    let value: Backend
    init(_ value: Backend) {
        self.value = value
    }
}
@MainActor
private final class Model: ServiceInjectable {
    @Injected
    var original: Existing
    @LazyInjected(Wrapper.self)
    var api
    // 旧式预建对象显式绑定测试。普通路由对象由构造事务直接注入。
    func modoraInject(_ context: InjectionContext) throws {
        try _original.bind(to: context)
        try _api.bind(to: context)
    }
}
private final class Short {}
private final class Long {
    let short: Short
    init(_ p: Short) {
        short = p
    }
}
private struct Write: ActionRoute {
    @MainActor
    static var requiredServices: [Any.Type] {
        [Short.self]
    }
}
private final class Shop: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Write.self, owner: Shop.self) { _, c in
                _ = try c.resolve(Long.self)
            }
        ]
    }
}
private final class App: SubApplication {
    var created = false
    func moduleDidCreate() {
        created = true
    }
    func home(_ router: ModuleRouter) -> Bool {
        created
    }
}
private struct Open: ModuleRoute {}
@RouteProvider
private enum Routes {
    @Route
    static func open(_ r: Open) -> String {
        "visible"
    }
}
private final class Reentry: BizModule {
    static var m: ModoraManager?
    static var events = [String]()
    func moduleDidCreate() {
        Self.events.append("create")
        Self.m?.resetSession()
    }
    func synchronizeLifecycle(_ state: LifecycleSnapshot) {
        Self.events.append("sync")
    }
    func handle(_ event: ModuleLifecycleEvent) -> String {
        Self.events.append(event.rawValue)
        return ""
    }
}
@MainActor
final class TransactionBoundaryTests: XCTestCase {
    /// 第二次访问必须经过新的构造链。旧页在失败前已经使用的服务不能一起清空。
    func testRetryOnlyRebuildsFailedPageDelta() async throws {
        Backend.starts = 0
        let m = ModoraManager(
            types: [Backend.self],
            services: [
                ServiceFactory(Existing.self, scope: .page) {
                    Existing()
                },
                ServiceFactory(Intermediate.self, scope: .page) { context in
                    Intermediate(try context.resolve(Backend.self))
                },
                ServiceFactory(Wrapper.self, scope: .page) { context in
                    Wrapper(try context.resolve(Intermediate.self).backend)
                }
            ]
        )
        let model = try await m.bind(Model())
        let original = model.value.original
        do {
            _ = try await model.value.api.value
            XCTFail()
        } catch ModoraError.initializationFailed {}
        let retry = try await model.value.api.value
        XCTAssertTrue(original === model.value.original)
        XCTAssertFalse(retry.value.destroyed)
        XCTAssertEqual(Backend.starts, 2)
        XCTAssertEqual(m.instances.count, 1)
        m.destroyInstance(m.modules[0])
        await m.waitUntilIdle()
        XCTAssertFalse(retry.value.destroyed)
    }
    func testActionFactoryCannotCapturePage() async throws {
        let m = ModoraManager(
            types: [Shop.self],
            services: [
                ServiceFactory(Short.self, scope: .page) {
                    Short()
                },
                ServiceFactory(Long.self, scope: .application) { c in
                    Long(try c.resolve(Short.self))
                }
            ]
        )
        do {
            try await m.perform(Write())
            XCTFail()
        } catch ModoraError.lifetimeMismatch {}
        XCTAssertTrue(m.instances.isEmpty)
    }
    func testCreationPrecedesHome() async {
        let m = ModoraManager(types: [App.self])
        m.open(m.modules[0])
        await m.waitUntilIdle()
        XCTAssertEqual(m.currentPage as? Bool, true)
    }
    func testStandaloneDestruction() async {
        let m = ModoraManager(types: [Routes.self])
        m.open(Open())
        await m.waitUntilIdle()
        XCTAssertNotNil(m.currentPage)
        m.destroyInstance(m.routeProviders[0])
        await m.waitUntilIdle()
        XCTAssertNil(m.currentPage)
        XCTAssertTrue(m.canOpen(Open()))
    }
    func testResetDuringCreationStopsDelivery() async {
        Reentry.events = []
        let m = ModoraManager(types: [Reentry.self])
        Reentry.m = m
        defer {
            Reentry.m = nil
        }
        m.start(Reentry.self)
        await m.waitUntilIdle()
        XCTAssertEqual(Reentry.events, ["create", ModuleLifecycleEvent.destroy.rawValue])
    }
}

/// 即使父作用域是 nil，嵌套 transient 也不能消费直接参数。
private struct Nested: ActionRoute {
    @MainActor
    static var requiredServices: [Any.Type] {
        [Short.self]
    }
    let check: @MainActor (Short, Short) -> Void
}
private struct Ping: ActionRoute {
    let call: @MainActor () throws -> Void
}
private struct Pull: TypedRoute {
    typealias Output = Detached
}
private final class Detached: RouteScopeObject {
    let router: ModuleRouter
    init(_ router: ModuleRouter) {
        self.router = router
    }
}
@RouteProvider
private enum Operations {
    @Route
    static func ping(_ request: Ping) throws {
        try request.call()
    }
    @Route
    static func nested(_ request: Nested, context: RouteContext) throws {
        let nested = try context.resolve(Long.self)
        request.check(nested.short, try context.resolve(Short.self))
    }
    @Route
    static func pull(_ request: Pull, router: ModuleRouter) -> Detached {
        Detached(router)
    }
}

private struct NeedsBackend: ServiceInjectable {
    func modoraInject(_ context: InjectionContext) throws {
        _ = try context.resolve(Backend.self)
    }
}
private final class TwoPhase: SubApplication {
    static var events: [String] = []
    func moduleDidCreate() {
        Self.events.append("create")
    }
    func home(_ router: ModuleRouter) -> NeedsBackend {
        Self.events.append("home")
        return NeedsBackend()
    }
    func moduleWillDestroy() {
        Self.events.append("destroy")
    }
}

extension TransactionBoundaryTests {
    func testSecondBatchCompensatesFirstAndPreservesOldScreen() async throws {
        Backend.starts = 0
        TwoPhase.events = []
        let m = ModoraManager(types: [Routes.self, TwoPhase.self, Backend.self])
        m.open(Open())
        await m.waitUntilIdle()
        let previous = try XCTUnwrap(m.presentationID)
        let item = try XCTUnwrap(m.descriptor(for: TwoPhase.self))
        m.open(item)
        await m.waitUntilIdle()
        XCTAssertEqual(m.presentationID, previous)
        XCTAssertEqual(TwoPhase.events, ["create", "home", "destroy"])
        XCTAssertTrue(m.instances.isEmpty)
        m.open(item)
        await m.waitUntilIdle()
        m.open(item)
        await m.waitUntilIdle()
        XCTAssertEqual(TwoPhase.events, ["create", "home", "destroy", "create", "home", "home"])
        XCTAssertEqual(m.instances.count, 2)
    }

    func testTransientFactoryDoesNotConsumePrefetch() async throws {
        var constructed: [Short] = []
        let m = ModoraManager(
            types: [Operations.self],
            services: [
                ServiceFactory(Short.self, scope: .transient) {
                    let result = Short()
                    constructed.append(result)
                    return result
                },
                ServiceFactory(Long.self, scope: .transient) { c in
                    Long(try c.resolve(Short.self))
                }
            ]
        )
        try await m.perform(
            Nested { nested, direct in
                XCTAssertTrue(constructed.first === direct)
                XCTAssertTrue(constructed.last === nested)
            }
        )
        XCTAssertEqual(constructed.count, 2)
    }

    func testDirectOperationChecksPolicyAndNeverRetries() async throws {
        let m = ModoraManager(types: [Operations.self])
        var calls = 0
        let action = Ping {
            calls += 1
            throw CancellationError()
        }
        m.shouldOpenRoute = { _ in
            false
        }
        do {
            try await m.perform(action)
            XCTFail()
        } catch ModoraError.navigationRejected {}
        XCTAssertEqual(calls, 0)
        m.shouldOpenRoute = nil
        do {
            try await m.perform(action)
            XCTFail()
        } catch is CancellationError {}
        XCTAssertEqual(calls, 1)
        XCTAssertNil(m.presentationID)
        XCTAssertTrue(m.instances.isEmpty)
    }

    func testDestroyDoesNotRevokeSiblingOrOtherWindow() async throws {
        let a = ModoraManager(types: [Operations.self, Routes.self])
        let b = ModoraManager(types: [Operations.self])
        let sibling = try await a.resolve(Pull())
        let other = try await b.resolve(Pull())
        a.open(Open())
        await a.waitUntilIdle()
        a.open(Pull())
        await a.waitUntilIdle()
        let old = try XCTUnwrap(a.currentPage as? Detached)
        a.destroyInstance(try XCTUnwrap(a.descriptor(for: Operations.self)))
        await a.waitUntilIdle()
        XCTAssertFalse(a.canGoBack)
        XCTAssertFalse(old.router.canOpen(Pull()))
        XCTAssertTrue(sibling.router.canOpen(Pull()))
        a.resetSession()
        await a.waitUntilIdle()
        XCTAssertFalse(sibling.router.canOpen(Pull()))
        XCTAssertTrue(other.router.canOpen(Pull()))
    }
}
