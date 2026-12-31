import ModoraCore
import ModoraService
import XCTest

private protocol Reading: AnyObject {}
private final class Token: Reading {}
private final class Missing {}
@MainActor
private final class SharedObject {
    @OptionalInjected
    var local: Token?
}
private final class Dependency {}
private final class Consumer {
    init(_ dependency: Dependency) {}
}
private enum Failure: Error { case factory }

@MainActor
private final class GenericModel<T> {
    @Injected
    var required: T
    @OptionalInjected
    var optional: T?
    @LazyInjected(T.self)
    var deferred
}

@MainActor
private final class Prebuilt {
    @Injected
    var token: Token
}

/// 每个测试独立安装并撤销来源。根管理器由测试持有，不能依赖前一个测试留下的单例。
@MainActor
final class OnDemandInjectionTests: XCTestCase {
    func testDirectGenericAndExistentialAccessUsesOneFactory() async throws {
        var count = 0
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Reading.self, scope: .application) {
                    count += 1
                    return Token() as any Reading
                }
            ]
        )
        try manager.installApplicationServices()
        defer { manager.removeApplicationServices() }
        let model = GenericModel<any Reading>()
        XCTAssertEqual(count, 0)
        let first = try XCTUnwrap(model.optional)
        XCTAssertTrue(first === model.required)
        let lazy = try await model.deferred.value
        let cached = try await model.deferred.value
        XCTAssertTrue(first === lazy && first === cached)
        XCTAssertEqual(count, 1)
        let missing = GenericModel<Missing>()
        XCTAssertNil(missing.optional)
        XCTAssertThrowsError(try missing.$required.value())
        do {
            _ = try await missing.deferred.value
            XCTFail()
        } catch ModoraError.missingService {}
    }

    func testSharedFactoryDoesNotCaptureItsFirstWindow() throws {
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Token.self, scope: .scene) { Token() },
                ServiceFactory(SharedObject.self, scope: .application) { SharedObject() }
            ]
        )
        let shared = try manager.withServiceScope {
            try GenericModel<SharedObject>().$required.value()
        }
        XCTAssertNil(shared.local)
        let ordinary = try manager.withServiceScope { SharedObject() }
        XCTAssertNotNil(ordinary.local)
    }

    func testWindowIsExplicitAndRevokedAfterReset() async throws {
        let factory = ServiceFactory(Token.self, scope: .session) { Token() }
        let left = ModoraManager(types: [], services: [factory])
        let right = ModoraManager(types: [], services: [factory])
        try left.installApplicationServices()
        defer { left.removeApplicationServices() }
        XCTAssertThrowsError(try right.installApplicationServices())
        XCTAssertNil(GenericModel<Token>().optional)
        let first = try left.withServiceScope { GenericModel<Token>() }
        let second = try right.withServiceScope { GenericModel<Token>() }
        XCTAssertFalse(first.required === second.required)
        try right.withServiceScope { XCTAssertNil(first.optional) }
        let outside = try left.withServiceScope {
            Task { @MainActor in GenericModel<Token>().optional == nil }
        }
        let denied = await outside.value
        XCTAssertTrue(denied)
        weak var weakToken: Token?
        do {
            let token = try await first.deferred.value
            weakToken = token
        }
        left.resetSession()
        await left.waitUntilIdle()
        XCTAssertNil(first.optional)
        XCTAssertNil(weakToken)
        XCTAssertNotNil(second.optional)
        do {
            _ = try await first.deferred.value
            XCTFail()
        } catch ModoraError.injectionEnded {}
    }

    func testRevocationAndReinstallationNeverRetargetOldProperties() throws {
        let manager = ModoraManager(
            types: [],
            services: [ServiceFactory(Token.self, scope: .application) { Token() }]
        )
        try manager.installApplicationServices()
        defer { manager.removeApplicationServices() }
        let model = GenericModel<Token>()
        let callerOwned = model.required
        manager.removeApplicationServices()
        try manager.installApplicationServices()
        XCTAssertNil(model.optional)
        XCTAssertThrowsError(try model.$required.value())
        XCTAssertTrue(callerOwned === GenericModel<Token>().required)
    }

    func testFactoryFailureRollsBackBeforeRetry() throws {
        var attempts = 0
        weak var child: Dependency?
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Dependency.self, scope: .scene) {
                    let value = Dependency()
                    child = value
                    return value
                },
                ServiceFactory(Token.self, scope: .scene) { resolver in
                    _ = try resolver.resolve(Dependency.self)
                    attempts += 1
                    if attempts == 1 { throw Failure.factory }
                    return Token()
                }
            ]
        )
        let model = try manager.withServiceScope { GenericModel<Token>() }
        XCTAssertEqual(attempts, 0)
        XCTAssertNil(model.optional)
        XCTAssertNil(child)
        XCTAssertNotNil(try model.$required.value())
        XCTAssertNotNil(child)
        XCTAssertEqual(attempts, 2)
    }

    func testGraphChecksMissingAndShorterLifetimesBeforeConstruction() throws {
        let service = ServiceFactory.typed(
            Consumer.self,
            scope: .application,
            constructor: Consumer.init
        )
        XCTAssertThrowsError(
            try ModoraManager(types: [], services: [service]).validateServiceGraph()
        ) {
            guard case ModoraError.missingService = $0 else { return XCTFail("\($0)") }
        }
        let short = ServiceFactory.typed(
            Dependency.self,
            scope: .session,
            constructor: Dependency.init
        )
        XCTAssertThrowsError(
            try ModoraManager(types: [], services: [service, short]).validateServiceGraph()
        ) {
            guard case ModoraError.lifetimeMismatch = $0 else { return XCTFail("\($0)") }
        }
        let cycle = ServiceFactory.typed(
            Dependency.self,
            scope: .application,
            constructor: { (_: Consumer) in Dependency() }
        )
        XCTAssertThrowsError(
            try ModoraManager(types: [], services: [service, cycle]).validateServiceGraph()
        ) {
            guard case ModoraError.circularDependency = $0 else { return XCTFail("\($0)") }
        }
    }

    func testRevocationInsideFactoryRollsBackAndNeverReattaches() throws {
        var revoke: (() -> Void)?
        weak var temporary: Token?
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Token.self, scope: .application) {
                    let token = Token()
                    temporary = token
                    revoke?()
                    return token
                }
            ]
        )
        try manager.installApplicationServices()
        defer { manager.removeApplicationServices() }
        let stale = GenericModel<Token>()
        revoke = { [weak manager] in manager?.removeApplicationServices() }
        XCTAssertNil(stale.optional)
        XCTAssertNil(temporary)
        revoke = nil
        try manager.installApplicationServices()
        XCTAssertNil(stale.optional)
        XCTAssertNotNil(GenericModel<Token>().optional)
    }

    func testTypedFactoryConstructsItsDeclaredDependencies() throws {
        let manager = ModoraManager(
            types: [],
            services: [
                .typed(Dependency.self, scope: .application, constructor: Dependency.init),
                .typed(Consumer.self, scope: .application, constructor: Consumer.init)
            ]
        )
        try manager.installApplicationServices()
        defer { manager.removeApplicationServices() }
        XCTAssertNotNil(try GenericModel<Consumer>().$required.value())
    }

    func testLastWaiterCancelsBeforeCommit() async throws {
        var cancel: (() -> Void)?
        var count = 0
        weak var temporary: Token?
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Token.self, scope: .scene) {
                    count += 1
                    let token = Token()
                    temporary = token
                    cancel?()
                    return token
                }
            ]
        )
        let model = try manager.withServiceScope { GenericModel<Token>() }
        let waiter = Task { @MainActor in _ = try await model.deferred.value }
        cancel = { waiter.cancel() }
        do {
            try await waiter.value
            XCTFail()
        } catch is CancellationError {}
        cancel = nil
        await manager.waitUntilIdle()
        XCTAssertNil(temporary)
        _ = try await model.deferred.value
        XCTAssertEqual(count, 2)
    }

    /// 构造事务只接管本次初始化的包装器。即使临时对象成功解析过同类型服务，
    /// 外部对象也没有获得绑定。作用域存活不代表返回值的每个属性均已准备。
    func testTemporaryBindingCannotGrantAccessToPrebuiltRoot() async throws {
        let manager = ModoraManager(
            types: [],
            services: [ServiceFactory(Token.self, scope: .page) { Token() }]
        )
        let old = Prebuilt()
        let mixed = try await manager.make {
            _ = Prebuilt()
            return old
        }
        XCTAssertTrue(mixed.value === old)
        XCTAssertThrowsError(try mixed.value.$token.value()) { error in
            guard case ModoraError.injectionEnded = error else {
                return XCTFail("外部属性应保持未绑定")
            }
        }
        let created = try await manager.make { Prebuilt() }
        XCTAssertNoThrow(try created.value.$token.value())
    }
}

extension OnDemandInjectionTests {
    /// 与 RegistrationIdentity.sh 的静态用例共享相同的依赖形状。瞬时节点必须继承外层寿命，
    /// 即使先从允许持有页面对象的路径访问过，也不能跳过应用缓存的独立检查。
    func testTransientGraphIsValidatedWithoutConstructingServices() throws {
        struct Leaf {}
        struct Middle { let leaf: Leaf }
        struct Outer { let middle: Middle }
        struct Shared { let middle: Middle }
        var created = 0
        let factories: [ServiceFactory] = [
            .typed(Outer.self, scope: .page, constructor: Outer.init),
            .typed(Middle.self, scope: .transient, constructor: Middle.init),
            .typed(
                Leaf.self,
                scope: .page,
                constructor: {
                    created += 1
                    return Leaf()
                }
            )
        ]
        try ModoraManager(types: [], services: factories).validateServiceGraph()
        let shared = ServiceFactory.typed(
            Shared.self,
            scope: .application,
            constructor: Shared.init
        )
        XCTAssertThrowsError(
            try ModoraManager(types: [], services: factories + [shared]).validateServiceGraph()
        ) {
            guard case ModoraError.lifetimeMismatch = $0 else { return XCTFail("应拒绝间接持有页面服务") }
        }
        XCTAssertThrowsError(
            try ModoraManager(types: [], services: factories + factories).validateServiceGraph()
        )
        XCTAssertEqual(created, 0)
    }
}
