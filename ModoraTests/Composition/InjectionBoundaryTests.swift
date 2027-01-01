import ModoraCore
import ModoraModule
import ModoraService
import ModoraRouter
import ModoraTesting
import XCTest

private final class Token {}

/// 原有业务可能同时使用协议钩子和包装器。首次解析必须只创建一个实例并保留回调顺序。
@BizModule
@MainActor
private final class LegacyProvider: BizModule {
    static var provides: [Any.Type] { [LegacyProvider.self] }
    @Injected
    var required: Token
    @OptionalInjected
    var optional: Token?
    @LazyInjected(Token.self)
    var deferred
    var calls: [String] = []

    func modoraInject(_ context: InjectionContext) throws {
        try _required.bind(to: context)
        try _optional.bind(to: context)
        try _deferred.bind(to: context)
        calls.append("modoraInject")
    }

    func inject(_ context: InjectionContext) throws {
        calls.append("inject")
    }

    func moduleDidCreate() {
        calls.append("moduleDidCreate")
    }
}

@MainActor
private final class ManualModel: ServiceInjectable {
    @Injected
    var token: Token
    @OptionalInjected
    var optional: Token?
    @LazyInjected(Token.self)
    var deferred
    var callbacks = 0

    func modoraInject(_ context: InjectionContext) throws {
        callbacks += 1
        try _token.bind(to: context)
        try _optional.bind(to: context)
        try _deferred.bind(to: context)
    }
}

@MainActor
private final class RejectingChild: ServiceInjectable {
    enum Failure: Error { case rejected }
    @Injected
    var token: Token

    func modoraInject(_ context: InjectionContext) throws {
        try _token.bind(to: context)
        throw Failure.rejected
    }
}
@MainActor
private final class Parent: ServiceInjectable {
    let child: RejectingChild
    let release: @MainActor @Sendable () -> Void
    init(_ child: RejectingChild, release: @escaping @MainActor @Sendable () -> Void) {
        self.child = child
        self.release = release
    }
    func modoraInject(_ context: InjectionContext) throws {
        try context.onRelease(release)
        try context.bind(child)
    }
}
@MainActor
private final class Loop: ServiceInjectable {
    weak var other: Loop?
    func modoraInject(_ context: InjectionContext) throws {
        if let other { try context.bind(other) }
    }
}

@MainActor
private final class ReadyModel {
    @OptionalInjected
    var optional: Token?
}
private protocol Alias: AnyObject {}
@MainActor
private final class AutomaticRoot: Alias {
    @LazyInjected(Alias.self)
    var link
}
@MainActor
private final class ManualChild: ServiceInjectable {
    @LazyInjected(Alias.self)
    var link
    func modoraInject(_ context: InjectionContext) throws {
        try _link.bind(to: context)
    }
}
@MainActor
private final class ManualParent: Alias, ServiceInjectable {
    let child = ManualChild()
    func modoraInject(_ context: InjectionContext) throws {
        try context.bind(child)
    }
}
private final class WeakRoot {
    weak var value: AutomaticRoot?
}
@MainActor
private final class Ordinary {
    @Injected
    var token: Token
    @OptionalInjected
    var optional: Token?
    @LazyInjected(Token.self)
    var deferred
}

@MainActor
private final class PageParent {
    @Injected
    var child: Ordinary
}

private struct ManualRequest: TypedRoute {
    typealias Output = ManualModel
}
@RouteProvider
private enum ManualRoutes {
    @Route
    static func model(_ input: ManualRequest, context: RouteContext) throws -> ManualModel {
        try context.make { ManualModel() }
    }
}

@MainActor
final class InjectionBoundaryTests: XCTestCase {
    private func manager() -> ModoraManager {
        ModoraManager(
            types: [ManualRoutes.self],
            services: [
                ServiceFactory(Token.self, scope: .scene) { Token() }
            ]
        )
    }

    /// 子对象绑定一部分属性后主动拒绝交付。错误必须穿透父对象并立即执行补偿。
    func testNestedManualFailureRollsBack() async throws {
        let m = manager()
        let child = RejectingChild()
        var releases = 0
        do {
            _ = try await m.make {
                // 同一事务的其他对象已成功绑定，也不能跳过预建子对象的显式检查。
                _ = ManualModel()
                return Parent(child) { releases += 1 }
            }
            XCTFail("嵌套失败不能交付租约")
        } catch RejectingChild.Failure.rejected {}
        XCTAssertEqual(releases, 1)
        let pending = await m.outstandingScopesForTesting()
        XCTAssertEqual(pending, 0)
        XCTAssertThrowsError(try child.$token.value())
    }

    /// 包装器先于对象构造完成，随后旧钩子会再请求同一绑定。不能重复建服务或重复执行钩子。
    func testExistingModuleHookOrderAndSingleInstance() async throws {
        var creations = 0
        let host = ModoraManager(
            types: [LegacyProvider.self],
            services: [
                ServiceFactory(Token.self, scope: .scene) {
                    creations += 1
                    return Token()
                }
            ]
        )
        let model = try await host.service(LegacyProvider.self)
        let old = try await model.deferred.value
        let current = try await model.deferred.value
        XCTAssertTrue(model.required === old && model.optional === current && old === current)
        XCTAssertEqual(creations, 1)
        XCTAssertEqual(model.calls, ["modoraInject", "inject", "moduleDidCreate"])
    }

    func testManualHookOnlyRunsOnce() async throws {
        let m = manager()
        let scope = try await m.make { ManualModel() }
        let object = scope.value
        XCTAssertEqual(object.callbacks, 1)
        let deferred = try await object.deferred.value
        XCTAssertTrue(try object.$token.value() === deferred && object.optional === deferred)
        let route = try await m.resolveScoped(ManualRequest())
        XCTAssertEqual(route.value.callbacks, 1)
        XCTAssertTrue(try route.value.$token.value() === deferred)
    }

    func testApplicationDefaultDoesNotBlockExplicitManualBinding() async throws {
        let m = manager()
        try m.installApplicationServices()
        defer { m.removeApplicationServices() }
        let scope = try await m.bind(ManualModel())
        let deferred = try await scope.value.deferred.value
        XCTAssertTrue(
            try scope.value.$token.value() === deferred && scope.value.optional === deferred
        )
    }

    func testWindowRootCannotBeAdoptedByAnotherManager() async throws {
        let left = manager()
        let right = manager()
        let first = try left.withServiceScope { Ordinary() }
        let original = try first.$token.value()
        do {
            _ = try await right.make { first }
            XCTFail("不允许借用已有窗口的对象")
        } catch ModoraError.alreadyBound {}
        XCTAssertThrowsError(try right.withServiceScope { first })
        let other = try await right.service(Token.self)
        XCTAssertFalse(original === other)
        let later = try await first.deferred.value
        XCTAssertTrue(later === original)
        let bound = try await left.make { Ordinary() }
        try right.withServiceScope {
            XCTAssertNil(bound.value.optional)
            XCTAssertThrowsError(try bound.value.$token.value())
        }
        XCTAssertTrue(bound.value.optional === original)
    }

    /// 间接构造的页面缓存子对象要继承来源，且只由页面持有，不能反向延长租约。
    func testWrapperConstructedPageChildUsesParentTransaction() async throws {
        let child = ServiceFactory(Ordinary.self, scope: .page) { Ordinary() }
        let m = ModoraManager(
            types: [],
            services: [
                child, ServiceFactory(Token.self, scope: .page) { Token() }
            ]
        )
        weak var reference: Ordinary?
        do {
            let scope = try await m.make { PageParent() }
            let model = try scope.value.$child.value()
            reference = model
            let token = try model.$token.value()
            let lazy = try await model.deferred.value
            XCTAssertTrue(token === model.optional && token === lazy)
        }
        await m.waitUntilIdle()
        XCTAssertNil(reference)
        let missing = ModoraManager(types: [], services: [child])
        do {
            _ = try await missing.make { PageParent() }
            XCTFail("子对象缺少依赖时必须回滚")
        } catch ModoraError.missingService {}
        let pending = await missing.outstandingScopesForTesting()
        XCTAssertEqual(pending, 0)
    }

    func testManualCycleIsRejectedBeforeRecursing() async throws {
        let first = Loop()
        let second = Loop()
        first.other = second
        second.other = first
        let m = manager()
        do {
            _ = try await m.bind(first)
            XCTFail("循环手写绑定必须失败")
        } catch ModoraError.circularDependency {}
    }

    func testErasedAndExplicitRootsStillBelongToOriginalWindow() async throws {
        let a = manager()
        let b = manager()
        let erased: Any = try a.withServiceScope { Ordinary() as Any }
        do {
            _ = try await b.make { erased }
            XCTFail("类型擦除不能绕开窗口检查")
        } catch ModoraError.alreadyBound {}
        let manual = try await a.bind(ManualModel())
        XCTAssertThrowsError(try b.withServiceScope { manual.value })
        let ready = try a.withReadyInjection { ReadyModel() }
        try b.withServiceScope { XCTAssertNil(ready.optional) }
        XCTAssertNotNil(ready.optional)
    }

    func testSharedServiceIsNotMarkedAsAnExclusiveWindowRoot() throws {
        let context = ApplicationContext()
        let factory = ServiceFactory(Token.self, scope: .application) { Token() }
        let a = ModoraManager(types: [], services: [factory], applicationContext: context)
        let b = ModoraManager(types: [], services: [factory], applicationContext: context)
        let first = try a.withServiceScope { try Ordinary().$token.value() }
        let second = try b.withServiceScope { try Ordinary().$token.value() }
        XCTAssertTrue(first === second)
    }

    /// 即使直接接收方是子模型，也要拒绝延迟服务经协议别名回指页面根。
    func testNestedDeferredCannotCacheParent() async throws {
        weak var root: ManualParent?
        let m = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Alias.self, scope: .page) { try XCTUnwrap(root) as any Alias }
            ]
        )
        do {
            let scope = try await m.bind(ManualParent())
            root = scope.value
            do {
                _ = try await scope.value.child.link.value
                XCTFail("子模型的延迟缓存不得反向持有页面根")
            } catch ModoraError.circularDependency {}
        }
        await m.waitUntilIdle()
        XCTAssertNil(root)
        let pending = await m.outstandingScopesForTesting()
        XCTAssertEqual(pending, 0)
    }

    /// 工厂只通过弱引用返回自身，测试代码不能替包装器持有根对象。
    func testAutomaticLazyAliasDoesNotRetainRoot() async throws {
        let ref = WeakRoot()
        let m = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Alias.self, scope: .page) { try XCTUnwrap(ref.value) as any Alias }
            ]
        )
        do {
            let holder = try await m.make { AutomaticRoot() }
            ref.value = holder.value
            do {
                _ = try await holder.value.link.value
                XCTFail("自身别名不得进入延迟缓存")
            } catch ModoraError.circularDependency {}
        }
        await m.waitUntilIdle()
        XCTAssertNil(ref.value)
        let pending = await m.outstandingScopesForTesting()
        XCTAssertEqual(pending, 0)
    }
}

/// 服务最后一个引用由属性包装器持有。失效时析构回读必须得到明确的失效错误，不能发生独占访问冲突。
private final class ReentrantTransient {
    var onRelease: (@MainActor @Sendable () -> Void)?
    deinit {
        MainActor.assumeIsolated { onRelease?() }
    }
}

@MainActor
private final class ReentrantOwner {
    @Injected
    var required: ReentrantTransient
    @OptionalInjected
    var optional: ReentrantTransient?
    var ended = 0

    func verifyRelease() throws {
        required.onRelease = { [weak self] in
            guard let self else { return }
            do {
                _ = try self.$required.value()
                XCTFail("必选属性未撤权")
            } catch ModoraError.injectionEnded { self.ended += 1 } catch { XCTFail("必选属性返回错误类型不符") }
        }
        try XCTUnwrap(optional).onRelease = { [weak self] in
            guard let self else { return }
            do {
                _ = try self.$optional.value()
                XCTFail("可选属性未撤权")
            } catch ModoraError.injectionEnded { self.ended += 1 } catch { XCTFail("可选属性返回错误类型不符") }
        }
    }
}

extension InjectionBoundaryTests {
    @MainActor
    func testTransientDeinitCanReadInvalidatedWrappers() async throws {
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(ReentrantTransient.self, scope: .transient) { _ in
                    ReentrantTransient()
                }
            ]
        )
        let owner = try await manager.make { ReentrantOwner() }
        try owner.value.verifyRelease()
        manager.resetSession()
        await manager.waitForCleanup()
        XCTAssertFalse(owner.isValid)
        XCTAssertEqual(owner.value.ended, 2)
    }
}
