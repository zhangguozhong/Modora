import Foundation
#if MODORA_LEGACY_CORE
import ModoraCore
#else
import ModoraModule
import ModoraRouter
import ModoraService
#endif

/// 同一条路由解析同一个会话工厂，对照两版的首次和缓存命中成本。
/// 新版额外测量独立入口。旧版没有同名能力，单列数据避免虚构旧版基线。
private final class Session {}
private struct Fetch: TypedRoute {
    typealias Output = Int
}
private final class Provider: BizModule {
    static var factories: [ServiceFactory] {
        [
            ServiceFactory(Session.self, scope: .session) {
                Session()
            }
        ]
    }
}

@RouteProvider
private enum Requests {
    @Route
    static func fetch(_ request: Fetch, context: RouteContext) throws -> Int {
        ObjectIdentifier(try context.resolve(Session.self)).hashValue
    }
}

@main
struct ServicePerformance {
    @MainActor
    static func main() async throws {
        let iterations = Int(CommandLine.arguments[1])!
        let manager = ModoraManager(types: [Provider.self, Requests.self])
        func now() -> UInt64 {
            DispatchTime.now().uptimeNanoseconds
        }
        var start = now()
        let key = try await manager.resolve(Fetch())
        let first = now() - start
        start = now()
        for _ in 0..<iterations {
            let current = try await manager.resolve(Fetch())
            precondition(current == key)
        }
        await manager.waitUntilIdle()
        let cached = Double(now() - start) / Double(iterations)
        #if STANDALONE
        let solo = ModoraManager(types: [], services: Provider.factories)
        start = now()
        let initial = try await solo.service(Session.self)
        let cold = now() - start
        start = now()
        for _ in 0..<iterations {
            let current = try await solo.service(Session.self)
            precondition(current === initial)
        }
        let hit = Double(now() - start) / Double(iterations)
        precondition(solo.modules.isEmpty && solo.instances.isEmpty)
        for _ in 0..<iterations {
            weak var last: Session?
            do {
                let value = try await solo.service(Session.self)
                last = value
            }
            let firstSession = last === initial
            solo.resetSession()
            await solo.waitUntilIdle()
            precondition(firstSession || last == nil)
        }
        print(first, cached, cold, hit)
        #else
        print(first, cached)
        #endif
    }
}
