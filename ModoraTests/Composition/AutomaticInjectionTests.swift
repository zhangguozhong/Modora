import ModoraModule
import ModoraTesting
import ModoraCore
import ModoraRouter
import ModoraService
import XCTest

@Service(scope: .page)
private final class AutoToken {}
private final class MissingToken {}
@MainActor
private class BaseModel {
    @Injected
    var token: AutoToken
}
@MainActor
private final class AutoModel: BaseModel {
    @OptionalInjected
    var other: AutoToken?
    @LazyInjected(AutoToken.self)
    var later
    @OptionalInjected
    var missing: MissingToken?
}
@MainActor
private final class BrokenModel: BaseModel {
    @Injected
    var missing: MissingToken
}
private struct AutoRequest: ModuleRoute {}
@RouteProvider
private enum AutoRoutes {
    @Route
    static func show(_ request: AutoRequest) -> AutoModel { AutoModel() }
}

@MainActor
final class AutomaticInjectionTests: XCTestCase {
    func testDirectConstructionAndIsolation() async throws {
        let a = ModoraManager(types: [AutoToken.self])
        let b = ModoraManager(types: [AutoToken.self])
        let first = try await a.make { AutoModel() }
        let second = try await b.make { AutoModel() }
        let token = try first.value.$token.value()
        XCTAssertTrue(try first.value.$other.value() === token)
        XCTAssertNil(try first.value.$missing.value())
        let later = try await first.value.later.value
        XCTAssertTrue(later === token)
        XCTAssertFalse(try second.value.$token.value() === token)
        a.resetSession()
        await a.waitUntilIdle()
        XCTAssertFalse(first.isValid)
        XCTAssertThrowsError(try first.value.$token.value())
        XCTAssertThrowsError(try first.value.$missing.value())
        XCTAssertTrue(second.isValid)
    }
    func testRollback() async throws {
        let a = ModoraManager(types: [AutoToken.self])
        var failed: BrokenModel?
        do {
            _ = try await a.make {
                let result = BrokenModel()
                failed = result
                return result
            }
            XCTFail()
        } catch {}
        let result = try XCTUnwrap(failed)
        XCTAssertThrowsError(try result.$token.value())
    }
    func testRoute() async throws {
        let a = ModoraManager(types: [AutoToken.self, AutoRoutes.self])
        _ = try await a.openAndWait(AutoRequest())
        let page = try XCTUnwrap(a.currentPage as? AutoModel)
        XCTAssertNoThrow(try page.$token.value())
    }
}

@Service(scope: .session)
private final class SessionToken {}
@MainActor
private final class ReadyModel {
    @Injected
    var token: SessionToken
    @OptionalInjected
    var missing: MissingToken?
}

extension AutomaticInjectionTests {
    func testReadyOnlyAndNoImplicitFallback() async throws {
        let a = ModoraManager(types: [SessionToken.self])
        let b = ModoraManager(types: [SessionToken.self])
        XCTAssertThrowsError(try a.withReadyInjection { ReadyModel() })
        let left = try await a.service(SessionToken.self)
        let right = try await b.service(SessionToken.self)
        let pair = try a.withReadyInjection {
            let nested = try b.withReadyInjection { ReadyModel() }
            return (ReadyModel(), nested)
        }
        XCTAssertTrue(try pair.0.$token.value() === left)
        XCTAssertTrue(try pair.1.$token.value() === right)
        XCTAssertNil(try pair.0.$missing.value())
        XCTAssertThrowsError(try ReadyModel().$token.value())
        a.resetSession()
        XCTAssertThrowsError(try pair.0.$token.value())
        XCTAssertTrue(try pair.1.$token.value() === right)
    }

    func testPrebuiltRootCannotCrossWindows() async throws {
        let a = ModoraManager(types: [AutoToken.self])
        let b = ModoraManager(types: [AutoToken.self])
        let original = try await a.make { AutoModel() }
        do {
            _ = try await b.make { original.value }
            XCTFail()
        } catch ModoraError.alreadyBound {}
        XCTAssertNoThrow(try original.value.$token.value())
    }
}

private struct ForwardModel: ModuleRoute {
    let existing: AutoModel?
}
private struct NestedRequest: TypedRoute {
    typealias Output = NestedRoot
}
private final class NestedRoot: RouteScopeObject {
    let model: AutoModel
    init(_ model: AutoModel) { self.model = model }
}
@RouteProvider
private enum ForwardingRoutes {
    @Route
    static func forward(_ request: ForwardModel, context: RouteContext) throws -> AutoModel {
        if let existing = request.existing { return existing }
        return try context.make { AutoModel() }
    }

    @Route
    static func nested(_ request: NestedRequest, context: RouteContext) throws -> NestedRoot {
        let model = try context.make { try context.resolve(AutoModel.self) }
        return NestedRoot(model)
    }
}

extension AutomaticInjectionTests {
    func testRouteRefusesForeignRootAndRecognizesOwnContext() async throws {
        let a = ModoraManager(types: [AutoToken.self])
        let b = ModoraManager(types: [AutoToken.self, ForwardingRoutes.self])
        let original = try await a.make { AutoModel() }
        do {
            _ = try await b.openAndWait(ForwardModel(existing: original.value))
            XCTFail()
        } catch {}
        XCTAssertNil(b.currentPage)
        _ = try await b.openAndWait(ForwardModel(existing: nil))
        let page = try XCTUnwrap(b.currentPage as? AutoModel)
        XCTAssertFalse(try page.$token.value() === original.value.$token.value())
    }

    func testCachedChildDoesNotRetainLease() async throws {
        let manager = ModoraManager(
            types: [AutoToken.self, ForwardingRoutes.self],
            services: [
                ServiceFactory(AutoModel.self, scope: .page) { AutoModel() }
            ]
        )
        weak var child: AutoModel?
        do {
            let root = try await manager.resolve(NestedRequest())
            child = root.model
            XCTAssertNoThrow(try root.model.$token.value())
        }
        let outstanding = await manager.outstandingScopesForTesting()
        XCTAssertEqual(outstanding, 0)
        XCTAssertNil(child)
    }

    func testReadyFailureRevokesEscapedFieldsAndRefusesNestedCapture() async throws {
        let a = ModoraManager(types: [SessionToken.self])
        let b = ModoraManager(types: [SessionToken.self])
        _ = try await b.service(SessionToken.self)
        var escaped: ReadyModel?
        XCTAssertThrowsError(
            try b.withReadyInjection {
                escaped = ReadyModel()
                throw CancellationError()
            } as Void
        )
        let model = try XCTUnwrap(escaped)
        XCTAssertThrowsError(try model.$token.value())
        do {
            _ = try await a.make { try b.withReadyInjection { ReadyModel() } }
            XCTFail()
        } catch {}
    }
}

private final class PreparingProvider: BizModule {
    static var provides: [Any.Type] { [PreparingProvider.self] }
    static var inspect: (@MainActor () -> Void)?
    func prepare() async throws {
        await Task.yield()
        Self.inspect?()
        throw CancellationError()
    }
}
@MainActor
private final class WaitingModel {
    @Injected
    var provider: PreparingProvider
}

extension AutomaticInjectionTests {
    func testEscapedModelCannotReadProvisionalProvider() async {
        let manager = ModoraManager(types: [PreparingProvider.self])
        var escaped: WaitingModel?
        var checked = false
        PreparingProvider.inspect = {
            checked = true
            XCTAssertNotNil(escaped)
            XCTAssertNil(try? escaped?.$provider.value())
        }
        defer { PreparingProvider.inspect = nil }
        do {
            _ = try await manager.make {
                let model = WaitingModel()
                escaped = model
                return model
            }
            XCTFail()
        } catch {}
        XCTAssertTrue(checked)
        XCTAssertThrowsError(try escaped?.$provider.value())
        let scopes = await manager.outstandingScopesForTesting()
        XCTAssertEqual(scopes, 0)
    }
}

@MainActor
private struct ConstructedCard {
    @Injected
    var token: AutoToken
}
private struct CardRequest: ModuleRoute {}
@RouteProvider
private enum CardRoutes {
    @Route
    static func card(_ request: CardRequest, context: RouteContext) throws -> ConstructedCard {
        try context.make { ConstructedCard() }
    }
}

@MainActor
private final class ManualRecipient<T>: ServiceInjectable {
    @Injected
    var service: T

    func modoraInject(_ context: InjectionContext) throws {
        try _service.bind(to: context)
    }
}

extension AutomaticInjectionTests {
    func testValueReturnedFromContextMakeBindsOnlyOnce() async throws {
        let manager = ModoraManager(types: [AutoToken.self, CardRoutes.self])
        _ = try await manager.openAndWait(CardRequest())
        let card = try XCTUnwrap(manager.currentPage as? ConstructedCard)
        XCTAssertNoThrow(try card.$token.value())
    }

    /// 预建对象在调用方手中一直可见。即使同步钩子已经写完属性，异步准备
    /// 仍可能失败。在此期间不能通过属性投影取得尚未提交的模块实例。
    func testManualBindingWaitsForCommit() async {
        let manager = ModoraManager(types: [PreparingProvider.self])
        let model = ManualRecipient<PreparingProvider>()
        var checked = false
        PreparingProvider.inspect = {
            checked = true
            XCTAssertNil(try? model.$service.value())
        }
        defer { PreparingProvider.inspect = nil }
        do {
            _ = try await manager.bind(model)
            XCTFail("准备失败时不能交付预建对象")
        } catch {}
        XCTAssertTrue(checked)
        XCTAssertThrowsError(try model.$service.value())
        let scopes = await manager.outstandingScopesForTesting()
        XCTAssertEqual(scopes, 0)
    }

    func testManualBindingRevokedBeforeResetQueueDrains() async throws {
        let manager = ModoraManager(types: [SessionToken.self])
        let model = ManualRecipient<SessionToken>()
        let scope = try await manager.bind(model)
        XCTAssertNoThrow(try model.$service.value())
        manager.resetSession()
        XCTAssertThrowsError(try model.$service.value())
        XCTAssertFalse(scope.isValid)
        await manager.waitUntilIdle()
        XCTAssertThrowsError(try model.$service.value())
    }
}

@MainActor
private final class OptionalSession {
    @OptionalInjected
    var token: SessionToken?
}

@MainActor
private final class DeferredSession {
    @LazyInjected(SessionToken.self)
    var token
}

extension AutomaticInjectionTests {
    /// 严格缓存入口不能因复用窗口上下文而退化为按需创建。已注册但尚未预热
    /// 与未注册是两种情况，前者即使是可选属性也必须拒绝整个构造。
    func testReadyModeNeverStartsFactoriesOrAcceptsDeferredProperties() async throws {
        var calls = 0
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(SessionToken.self, scope: .session) {
                    calls += 1
                    return SessionToken()
                }
            ]
        )
        XCTAssertThrowsError(try manager.withReadyInjection { OptionalSession() }) { error in
            guard case InjectionError.notReady = error else { return XCTFail("冷缓存需要预热") }
        }
        XCTAssertEqual(calls, 0)
        let first = try manager.withServiceScope { ReadyModel() }
        XCTAssertEqual(calls, 0)
        let token = try first.$token.value()
        XCTAssertEqual(calls, 1)
        XCTAssertThrowsError(try manager.withReadyInjection { DeferredSession() }) { error in
            guard case InjectionError.notReady = error else { return XCTFail("不能隐式启动异步事务") }
        }
        let warm = try manager.withReadyInjection { OptionalSession() }
        XCTAssertTrue(try warm.$token.value() === token)
        XCTAssertEqual(calls, 1)
    }

    /// 模拟目录刷新。只替换注册目录，故意留下同类型缓存，验证读取使用的工厂
    /// 身份来自构造时的快照。首次构造时缺失的可选属性也不能拾取后来的服务。
    func testReadySnapshotRejectsReplacementAndIgnoresLateRegistration() async throws {
        let manager = ModoraManager(types: [])
        let absent = try manager.withReadyInjection { OptionalSession() }
        let first = ModoraManager(
            types: [],
            services: [
                ServiceFactory(SessionToken.self, scope: .session) { SessionToken() }
            ]
        )
        manager.catalog = first.catalog
        _ = try await manager.service(SessionToken.self)
        XCTAssertNil(try absent.$token.value())
        let hot = try manager.withReadyInjection { ReadyModel() }
        let replacement = ModoraManager(
            types: [],
            services: [
                ServiceFactory(SessionToken.self, scope: .session) { SessionToken() }
            ]
        )
        manager.catalog = replacement.catalog
        XCTAssertThrowsError(try hot.$token.value()) { error in
            guard case ModoraError.injectionEnded = error else { return XCTFail("不能采用新工厂") }
        }
    }

    /// 内层只读构造失败时必须恢复外层的窗口来源，不能把错误扩散到另一会话。
    func testNestedReadyFailureRestoresOnDemandWindow() async throws {
        let outer = ModoraManager(types: [SessionToken.self])
        let inner = ModoraManager(types: [SessionToken.self])
        let expected = try await outer.service(SessionToken.self)
        let model = try outer.withServiceScope {
            XCTAssertThrowsError(try inner.withReadyInjection { ReadyModel() })
            return ReadyModel()
        }
        XCTAssertTrue(try model.$token.value() === expected)
    }
}

extension AutomaticInjectionTests {
    /// 共享工厂中的包装器不继承调用页面的来源，也不能向外层登记只读模式的错误。
    /// 首次创建和再次命中缓存应有相同的交付结果。
    func testSharedFactoryCannotPoisonWindowWithDeferredField() throws {
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(DeferredSession.self, scope: .session) { DeferredSession() }
            ]
        )
        let first = try manager.withServiceScope { try Injected<DeferredSession>().value() }
        let second = try manager.withServiceScope { try Injected<DeferredSession>().value() }
        XCTAssertTrue(first === second)
    }
}
