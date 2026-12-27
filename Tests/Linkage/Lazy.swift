import ModoraModule
import ModoraService

@BizModule
@MainActor
final class Dependency: BizModule {
    static var provides: [Any.Type] {
        [Dependency.self]
    }
}

@BizModule
@MainActor
final class App: BizModule {
    @LazyInjected(Dependency.self)
    var dependency
}

@main
struct Client {
    @MainActor
    static func main() async throws {
        // 不调用 service，延迟注入自身必须能带入服务实现。
        let manager = ModoraManager()
        manager.start(App.self)
        await manager.waitUntilIdle()
        guard let app = manager.instances[ObjectIdentifier(App.self)] as? App else {
            fatalError("延迟注入的宿主未启动")
        }
        let key = ObjectIdentifier(Dependency.self)
        precondition(manager.instances[key] == nil)
        let dependency = try await app.dependency.get()
        precondition(manager.instances[key] === dependency)
    }
}
