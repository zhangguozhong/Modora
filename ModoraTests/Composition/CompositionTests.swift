import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

private protocol Reading: AnyObject {}
@Service(Reading.self, scope: .session)
private final class Reader: Reading {}
private final class AnotherReader: Reading {}
private final class Store {
    let reader: Reading
    init(_ value: Reading) {
        reader = value
    }
}
private final class Token {}
private final class PlainModule: BizModule {}
private final class Consumer: BizModule {
    var reader: Reading?
    func inject(_ context: InjectionContext) throws {
        reader = try context.resolve(Reading.self)
    }
}
private struct Number: TypedRoute {
    typealias Output = Int
    let release: @MainActor () -> Void
    init(_ release: @escaping @MainActor () -> Void = {}) {
        self.release = release
    }
}
private struct Screen: TypedRoute {
    typealias Output = Model
}
@Injectable
@MainActor
private final class Model {
    @Injected
    var reader: Reading
    @LazyInjected(Token.self)
    var token
}
@MainActor
private final class ExternalModel: ServiceInjectable {
    @Injected
    var reader: Reading
    @LazyInjected(Token.self)
    var token
    // 旧式预建对象显式绑定测试。普通路由对象由构造事务直接注入。
    func modoraInject(_ context: InjectionContext) throws {
        try _reader.bind(to: context)
        try _token.bind(to: context)
    }
}
@RouteProvider
private enum Routes {
    @Route
    static func number(_ request: Number, context: RouteContext) throws -> Int {
        try context.onRelease(request.release)
        return 42
    }
    @Route
    static func screen(_ request: Screen) -> Model {
        Model()
    }
}
private struct ShopRequest: TypedRoute {
    typealias Output = Bool
}
private final class Shop: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(ShopRequest.self) { (_: Shop, _, _) in
                true
            }
        ]
    }
}
private final class Account: BizModule {
    static var provides: [Any.Type] {
        [Account.self]
    }
    static var destroyed = 0
    func moduleWillDestroy() {
        Self.destroyed += 1
    }
    static var created = 0
    func moduleDidCreate() {
        Self.created += 1
    }
}
private final class Failing: BizModule {
    func inject(_ context: InjectionContext) throws {
        _ = try context.resolve(Account.self)
    }
    func prepare() async throws {
        throw CancellationError()
    }
}
private final class Circular: BizModule {
    static var provides: [Any.Type] {
        [Circular.self]
    }
    func inject(_ context: InjectionContext) throws {
        _ = try context.resolve(Token.self)
    }
}
private struct Write: ActionRoute {}
private final class Manual: SubApplication {
    static var calls = 0
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Write.self) { (_: Manual, _, _) -> Int in
                calls += 1
                return calls
            }
        ]
    }
}

/// 模拟应用级服务尚未提交时窗口被撤销。通过 continuation 而非固定延时控制并发顺序。
private final class PendingConsumer: BizModule {
    static var gate: CheckedContinuation<Void, Never>?
    func inject(_ context: InjectionContext) throws {
        _ = try context.resolve(Token.self)
    }
    func prepare() async throws {
        await withCheckedContinuation {
            Self.gate = $0
        }
        throw CancellationError()
    }
}

@MainActor
final class CompositionTests: XCTestCase {
    func testModuleOnly() async {
        let m = ModoraManager(types: [PlainModule.self])
        m.start(PlainModule.self)
        await m.waitUntilIdle()
        XCTAssertEqual(m.instances.count, 1)
        XCTAssertNil(m.presentationID)
    }
    func testRouterOnly() async throws {
        let m = ModoraManager(types: [Routes.self])
        var releases = 0
        do {
            let held = try await m.resolveScoped(
                Number {
                    releases += 1
                }
            )
            await m.waitUntilIdle()
            XCTAssertEqual(releases, 0)
            XCTAssertEqual(held.value, 42)
        }
        await m.waitUntilIdle()
        XCTAssertEqual(releases, 1)
        m.open(Number())
        await m.waitUntilIdle()
        XCTAssertEqual(m.currentPage as? Int, 42)
        XCTAssertTrue(m.instances.isEmpty)
        m.resetSession()
        await m.waitUntilIdle()
        XCTAssertNil(m.presentationID)
    }
    func testServiceOnlyAndDiscovery() async throws {
        let discovered = try await ModoraManager().service(Reading.self)
        XCTAssertTrue(discovered is Reader)
        let m = ModoraManager(types: [Reader.self])
        let a = try await m.service(Reading.self)
        let b = try await m.service(Reading.self)
        XCTAssertTrue(a === b)
        XCTAssertTrue(m.modules.isEmpty && m.instances.isEmpty)
        m.resetSession()
        let c = try await m.service(Reading.self)
        XCTAssertFalse(a === c)
    }
    func testModuleAndRouter() async throws {
        let m = ModoraManager(types: [Shop.self])
        let result = try await m.resolve(ShopRequest())
        XCTAssertTrue(result)
        XCTAssertEqual(m.instances.count, 1)
    }
    func testModuleAndService() async throws {
        let m = ModoraManager(types: [Consumer.self, Reader.self])
        m.start(Consumer.self)
        let value = try await m.service(Reading.self)
        XCTAssertTrue((m.instances.values.first as? Consumer)?.reader === value)
    }
    func testRouterAndService() async throws {
        let m = ModoraManager(
            types: [Routes.self, Reader.self],
            services: [
                ServiceFactory(Token.self, scope: .page) {
                    Token()
                }
            ]
        )
        let a = try await m.resolve(Screen())
        let b = try await m.resolve(Screen())
        XCTAssertTrue(a.reader === b.reader)
        let av = try await a.token.get(), bv = try await b.token.get()
        XCTAssertFalse(av === bv)
        XCTAssertTrue(m.instances.isEmpty)
        m.disconnect()
        m.destroyAllInstances()
        await m.waitUntilIdle()
        XCTAssertThrowsError(try a.$reader.value())
    }
    func testAllThreeAndMixedCycle() async throws {
        let factory = ServiceFactory(Token.self, scope: .page) { context in
            _ = try context.resolve(Account.self)
            return Token()
        }
        let m = ModoraManager(types: [Account.self, Routes.self, Reader.self], services: [factory])
        let page = try await m.resolve(Screen())
        _ = try await page.token.get()
        let provider = try XCTUnwrap(m.descriptor(for: Account.self))
        m.unload(provider)
        await m.waitUntilIdle()
        XCTAssertFalse(m.disabledModuleIDs.contains(provider.id))
        m.unload(provider, policy: .cascade)
        await m.waitUntilIdle()
        XCTAssertThrowsError(try page.$reader.value())
        let cycle = ModoraManager(
            types: [Circular.self],
            services: [
                ServiceFactory(Token.self, scope: .transient) { context in
                    _ = try context.resolve(Circular.self)
                    return Token()
                }
            ]
        )
        do {
            _ = try await cycle.service(Circular.self)
            XCTFail()
        } catch ModoraError.circularDependency {}
        XCTAssertTrue(cycle.instances.isEmpty)
    }
    func testExternalBindingAndScopeInvalidation() async throws {
        let m = ModoraManager(
            types: [Reader.self],
            services: [
                ServiceFactory(Token.self, scope: .page) {
                    Token()
                }
            ]
        )
        let holder = try await m.bind(ExternalModel())
        let model = holder.value
        _ = try await model.token.get()
        XCTAssertTrue(model.reader is Reader)
        m.resetSession()
        await m.waitUntilIdle()
        XCTAssertThrowsError(try model.$reader.value())
        let next = try await m.bind(model)
        XCTAssertTrue(next.value.reader is Reader)
    }
    func testFactoryLifetimeAndCycle() async throws {
        let m = ModoraManager(
            types: [Reader.self],
            services: [
                ServiceFactory(Store.self, scope: .application) { context in
                    Store(try context.resolve(Reading.self))
                },
                ServiceFactory(Token.self, scope: .transient) { context in
                    try context.resolve(Token.self)
                }
            ]
        )
        do {
            _ = try await m.service(Store.self)
            XCTFail()
        } catch ModoraError.lifetimeMismatch {}
        do {
            _ = try await m.service(Token.self)
            XCTFail()
        } catch ModoraError.circularDependency {}
    }
    func testTypedFactoryAndConflict() async throws {
        let m = ModoraManager(
            types: [Reader.self],
            services: [
                ServiceFactory(Store.self, scope: .session) { context in
                    Store(try context.resolve(Reading.self))
                }
            ]
        )
        let store = try await m.service(Store.self)
        let reader = try await m.service(Reading.self)
        XCTAssertTrue(store.reader === reader)
        let bad = ModoraManager(
            types: [Reader.self],
            services: [
                ServiceFactory(Reading.self, scope: .session) {
                    AnotherReader()
                }
            ]
        )
        do {
            _ = try await bad.service(Reading.self)
            XCTFail()
        } catch ModoraError.duplicateService {}
    }
    func testFailureCompensatesCreatedProviders() async {
        let m = ModoraManager(types: [Account.self, Failing.self])
        Account.created = 0
        Account.destroyed = 0
        m.start(Failing.self)
        await m.waitUntilIdle()
        XCTAssertTrue(m.instances.isEmpty)
        XCTAssertEqual(Account.created, 1)
        XCTAssertEqual(Account.destroyed, 1)
    }
    func testHandwrittenInvalidActionCannotRun() async throws {
        let m = ModoraManager(types: [Manual.self])
        Manual.calls = 0
        do {
            try await m.perform(Write())
            XCTFail()
        } catch ModoraError.invalidDestination {}
        XCTAssertEqual(Manual.calls, 0)
    }

    func testApplicationLeaseIsNotPublishedUntilCommit() async throws {
        let application = ApplicationContext()
        var created = 0
        let factory = ServiceFactory(Token.self, scope: .application) {
            created += 1
            return Token()
        }
        let first = ModoraManager(
            types: [PendingConsumer.self],
            services: [factory],
            applicationContext: application
        )
        let second = ModoraManager(types: [], services: [factory], applicationContext: application)
        first.start(PendingConsumer.self)
        while PendingConsumer.gate == nil {
            await Task.yield()
        }
        do {
            _ = try await second.service(Token.self)
            XCTFail()
        } catch ModoraError.serviceInitializing {}
        PendingConsumer.gate?.resume()
        PendingConsumer.gate = nil
        await first.waitUntilIdle()
        let committed = try await second.service(Token.self)
        XCTAssertEqual(created, 2)
        let same = try await first.service(Token.self)
        XCTAssertTrue(same === committed)
        first.destroyAllInstances()
        await first.waitUntilIdle()
        let again = try await second.service(Token.self)
        XCTAssertTrue(again === committed)
    }

    func testStandaloneLifetimeBoundaries() async throws {
        let m = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Token.self, scope: .scene) {
                    Token()
                },
                ServiceFactory(Reader.self, scope: .page) {
                    Reader()
                },
                ServiceFactory(AnotherReader.self, scope: .module) {
                    AnotherReader()
                }
            ]
        )
        m.connect(SceneContext())
        let value = try await m.service(Token.self)
        m.resetSession()
        let same = try await m.service(Token.self)
        XCTAssertTrue(same === value)
        m.disconnect()
        do {
            _ = try await m.service(Token.self)
            XCTFail()
        } catch ModoraError.injectionEnded {}
        m.connect(SceneContext())
        let fresh = try await m.service(Token.self)
        XCTAssertFalse(fresh === value)
        do {
            _ = try await m.service(Reader.self)
            XCTFail()
        } catch ModoraError.lifetimeMismatch {}
        do {
            _ = try await m.service(AnotherReader.self)
            XCTFail()
        } catch ModoraError.lifetimeMismatch {}
    }
}
