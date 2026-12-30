import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

private protocol Alias: AnyObject {}
@MainActor
private final class LazyRoot: Alias, ServiceInjectable {
    @LazyInjected(Alias.self)
    var link
    // 旧式预建对象显式绑定测试。普通路由对象由构造事务直接注入。
    func modoraInject(_ context: InjectionContext) throws {
        try _link.bind(to: context)
    }
}
@MainActor
private final class RequiredRoot: Alias, ServiceInjectable {
    @Injected
    var link: any Alias
    // 旧式预建对象显式绑定测试。普通路由对象由构造事务直接注入。
    func modoraInject(_ context: InjectionContext) throws {
        try _link.bind(to: context)
    }
}
@MainActor
private final class OptionalRoot: Alias, ServiceInjectable {
    @OptionalInjected
    var link: (any Alias)?
    // 旧式预建对象显式绑定测试。普通路由对象由构造事务直接注入。
    func modoraInject(_ context: InjectionContext) throws {
        try _link.bind(to: context)
    }
}
private final class WeakReference {
    weak var value: (any Alias)?
}
private final class Leaf {}
private final class Middle {
    let leaf: Leaf
    init(_ leaf: Leaf) {
        self.leaf = leaf
    }
}
private final class Top {
    let middle: Middle
    init(_ middle: Middle) {
        self.middle = middle
    }
}
private struct Request: TypedRoute {
    typealias Output = Component
    let release: @MainActor () -> Void
}
private final class Component: RouteScopeObject {
    let router: ModuleRouter
    init(_ router: ModuleRouter) {
        self.router = router
    }
}
@RouteProvider
private enum Group {
    @Route
    static func make(_ request: Request, context: RouteContext) throws -> Component {
        try context.onRelease(request.release)
        return Component(context.router)
    }
}

@MainActor
final class CacheOwnershipTests: XCTestCase {
    /// 工厂只弱持有根对象，排除业务闭包自身造成的强引用。通过协议返回也要识别身份。
    func testRejectSelfReferencesWithoutReset() async throws {
        let ref = WeakReference()
        let m = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Alias.self, scope: .page) {
                    ref.value!
                }
            ]
        )
        do {
            let bound = try await m.bind(LazyRoot())
            ref.value = bound.value
            do {
                _ = try await bound.value.link.get()
                XCTFail()
            } catch ModoraError.circularDependency {}
        }
        await m.waitUntilIdle()
        XCTAssertNil(ref.value)
        do {
            let root = RequiredRoot()
            ref.value = root
            _ = try await m.bind(root)
            XCTFail()
        } catch ModoraError.circularDependency {}
        do {
            let root = OptionalRoot()
            ref.value = root
            _ = try await m.bind(root)
            XCTFail()
        } catch ModoraError.circularDependency {}
        await m.waitUntilIdle()
        XCTAssertNil(ref.value)
    }

    /// 父工厂首次执行时，中间节点已命中窗口缓存，仍需验证孙节点配置。
    func testTransitiveSharedIdentityAcrossWindows() async throws {
        let context = ApplicationContext()
        let leaf = ServiceFactory(Leaf.self, scope: .application) {
            Leaf()
        }
        let middle = ServiceFactory(Middle.self, scope: .application) { c in
            Middle(try c.resolve(Leaf.self))
        }
        let top = ServiceFactory(Top.self, scope: .application) { c in
            Top(try c.resolve(Middle.self))
        }
        func window(_ source: ServiceFactory) -> ModoraManager {
            ModoraManager(types: [], services: [source, middle, top], applicationContext: context)
        }
        let a = window(leaf)
        _ = try await a.service(Middle.self)
        let shared = try await a.service(Top.self)
        let b = window(
            ServiceFactory(Leaf.self, scope: .application) {
                Leaf()
            }
        )
        do {
            _ = try await b.service(Top.self)
            XCTFail()
        } catch ModoraError.incompatibleServiceConfiguration(let service, let dependency) {
            XCTAssertTrue(service == Top.self && dependency == Leaf.self)
        }
        let c = window(leaf)
        let same = try await c.service(Top.self)
        XCTAssertTrue(shared === same)
        let again = try await c.service(Top.self)
        XCTAssertTrue(shared === again)
    }

    func testCachedServiceFollowsQueueBoundaries() async throws {
        let m = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Leaf.self, scope: .session) {
                    Leaf()
                }
            ]
        )
        let original = try await m.service(Leaf.self)
        let cached = try await m.service(Leaf.self)
        XCTAssertTrue(cached === original)
        m.resetSession()
        let fresh = try await m.service(Leaf.self)
        XCTAssertFalse(fresh === original)
        m.connect(SceneContext())
        await m.waitUntilIdle()
        m.disconnect()
        do {
            _ = try await m.service(Leaf.self)
            XCTFail()
        } catch ModoraError.injectionEnded {}
    }

    func testPartialAndFullReleaseAllowReentry() async throws {
        let m = ModoraManager(types: [Group.self])
        let entry = try XCTUnwrap(m.descriptor(for: Group.self))
        var releases = 0
        var items: [Component] = []
        for _ in 0..<8 {
            items.append(
                try await m.resolve(
                    Request {
                        releases += 1
                        if releases == 8 {
                            m.open(Request {})
                        }
                    }
                )
            )
        }
        items.removeLast(4)
        await m.waitUntilIdle()
        XCTAssertEqual(releases, 4)
        m.unload(entry)
        await m.waitUntilIdle()
        XCTAssertFalse(m.disabledModuleIDs.contains(entry.id))
        XCTAssertTrue(
            items.allSatisfy {
                $0.router.canOpen(Request {})
            }
        )
        items.removeAll()
        await m.waitUntilIdle()
        XCTAssertEqual(releases, 8)
        XCTAssertTrue(m.currentPage is Component)
        m.destroyInstance(entry)
        m.unload(entry)
        await m.waitUntilIdle()
        XCTAssertTrue(m.disabledModuleIDs.contains(entry.id))
    }
}
