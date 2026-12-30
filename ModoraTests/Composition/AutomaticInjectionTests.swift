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
        let later = try await first.value.later.get()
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

@Injectable
@MainActor
private struct LegacyCard {
    @Injected
    var token: AutoToken
}
private struct CardRequest: ModuleRoute {}
@RouteProvider
private enum CardRoutes {
    @Route
    static func card(_ request: CardRequest, context: RouteContext) throws -> LegacyCard {
        try context.make { LegacyCard() }
    }
}

@Injectable
@MainActor
private final class LegacyWaitingModel {
    @Injected
    var provider: PreparingProvider
}

extension AutomaticInjectionTests {
    func testMacroValueReturnedFromContextMakeBindsOnlyOnce() async throws {
        let manager = ModoraManager(types: [AutoToken.self, CardRoutes.self])
        _ = try await manager.openAndWait(CardRequest())
        let card = try XCTUnwrap(manager.currentPage as? LegacyCard)
        XCTAssertNoThrow(try card.$token.value())
    }

    func testLegacyMakeAlsoWaitsForCommit() async {
        let manager = ModoraManager(types: [PreparingProvider.self])
        var escaped: LegacyWaitingModel?
        var checked = false
        PreparingProvider.inspect = {
            checked = true
            XCTAssertNotNil(escaped)
            XCTAssertNil(try? escaped?.$provider.value())
        }
        defer { PreparingProvider.inspect = nil }
        do {
            _ = try await manager.make {
                let value = LegacyWaitingModel()
                escaped = value
                return value
            }
            XCTFail()
        } catch {}
        XCTAssertTrue(checked)
        XCTAssertThrowsError(try escaped?.$provider.value())
    }
}
