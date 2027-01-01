import Foundation
import ModoraRouter

// 普通请求、带回执的请求和托管订阅分别计时；页面、配置和输入保持一致。
// 旧版本不定义 WITH_CALLBACKS，便于在相同编译器下直接对照。
private struct Visit: ModuleRoute {}
#if WITH_CALLBACKS
extension Visit: CallbackRoute {
    typealias Callbacks = (Int) -> Void
}
#endif

@RouteProvider
private enum Pages {
    @Route
    static func page(_ request: Visit, router: ModuleRouter) -> ModuleRouter {
        router
    }
}

@main
struct Measure {
    @MainActor
    static func main() async throws {
        var benchmarkConfiguration = ModoraConfiguration()
        benchmarkConfiguration.diagnostics.isEnabled = false
        benchmarkConfiguration.navigation.maximumHistoryCount = 0
        let manager = ModoraManager(
            types: [Pages.self],
            configuration: benchmarkConfiguration
        )
        let iterations = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 1000
        precondition(iterations > 0)
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        _ = try await manager.openAndWait(Visit())
        let start = now()
        for _ in 0..<iterations {
            manager.open(Visit())
            await manager.waitUntilIdle()
        }
        let opened = now()
        for _ in 0..<iterations {
            _ = try await manager.openAndWait(Visit())
        }
        let receipts = now()
        var samples = [opened - start, receipts - opened].map { Double($0) / Double(iterations) }
        #if WITH_CALLBACKS
        var received = 0
        let subscribed = now()
        for _ in 0..<iterations {
            _ = try await manager.open(Visit()) { received += $0 }.value()
        }
        let ready = now()
        let router = manager.currentRouter!
        let messages = iterations * 100
        for _ in 0..<messages {
            precondition(router.emit(Visit.self, value: 1))
        }
        let finished = now()
        precondition(received == messages)
        samples.append(Double(ready - subscribed) / Double(iterations))
        samples.append(Double(finished - ready) / Double(messages))
        #endif
        precondition(manager.lastError == nil)
        print(samples.map { String($0) }.joined(separator: " "))
    }
}
