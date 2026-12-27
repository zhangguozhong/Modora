import ModoraModule
import ModoraRouter

struct InlineRequest: TypedRoute {
    typealias Output = String
}

// 只有子应用自身的目的地。不存在独立路由组时，目的地也必须携带路由索引的安装入口。
final class InlineApp: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(InlineRequest.self) {
                (_: InlineApp, _: InlineRequest, _: ModuleRouter) in
                "inline"
            }
        ]
    }
}

@main
struct Client {
    @MainActor
    static func main() async throws {
        let manager = ModoraManager(types: [InlineApp.self])
        let result = try await manager.resolve(InlineRequest())
        precondition(result == "inline" && manager.routeProviders.isEmpty)
        precondition(manager.instances[ObjectIdentifier(InlineApp.self)] is InlineApp)
    }
}
