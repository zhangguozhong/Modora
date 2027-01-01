import Foundation
#if MODORA_LEGACY_CORE
import ModoraCore
#else
import ModoraModule
import ModoraRouter
import ModoraService
#endif

// 持有普通独立对象，同时反复导航到需要 whenUnused 服务的页面。
// 记录释放计数，避免把“没有真正执行清理”误认为性能提升。
private final class Component: NSObject, RouteScopeObject {}
private struct Make: TypedRoute {
    typealias Output = Component
    let released: @MainActor @Sendable () -> Void
}
private struct Show: ModuleRoute {}

@BizModule
private final class Provider: BizModule {
    static var retentionPolicy: ModuleRetentionPolicy {
        .whenUnused
    }
    static var provides: [Any.Type] {
        [Provider.self]
    }
}

@MainActor
private final class Screen {
    @Injected
    var provider: Provider
}

@RouteProvider
private enum Components {
    @Route
    static func build(_ request: Make, context: RouteContext) throws -> Component {
        try context.onRelease(request.released)
        return Component()
    }
}

@RouteProvider
private enum Screens {
    @Route
    static func show(_ request: Show) -> Screen {
        Screen()
    }
}

@main
struct PressureTest {
    @MainActor
    static func main() async throws {
        guard CommandLine.arguments.count == 3, let size = Int(CommandLine.arguments[1]),
            let opens = Int(CommandLine.arguments[2]), size >= 0, opens > 0
        else {
            fatalError("需要非负组件数量和正数打开次数")
        }
        var benchmarkConfiguration = ModoraConfiguration()
        benchmarkConfiguration.diagnostics.isEnabled = false
        benchmarkConfiguration.navigation.maximumHistoryCount = 0
        let m = ModoraManager(
            types: [Components.self, Screens.self, Provider.self],
            configuration: benchmarkConfiguration
        )
        var live: [Component] = []
        var released = 0
        for _ in 0..<size {
            live.append(
                try await m.resolve(
                    Make {
                        released += 1
                    }
                )
            )
        }
        m.open(Show())
        await m.waitUntilIdle()
        func now() -> UInt64 {
            DispatchTime.now().uptimeNanoseconds
        }
        let start = now()
        for _ in 0..<opens {
            m.open(Show())
            await m.waitUntilIdle()
        }
        precondition(m.currentPage is Screen && m.lastError == nil && released == 0)
        let opened = now()
        live.removeAll()
        // 旧版每个析构都会单独调度。两组都等待最后一次回调与队列结算。
        repeat {
            await Task.yield()
            await m.waitUntilIdle()
        } while released < size && now() - opened < 30_000_000_000
        let end = now()
        precondition(
            released == size && m.instances[ObjectIdentifier(Provider.self)] != nil
                && m.instances.keys.allSatisfy { id in
                    id == ObjectIdentifier(Provider.self)
                        || m.routeProviders.contains {
                            $0.id == id
                        }
                }
        )
        print(Double(opened - start) / Double(opens), Double(end - opened))
    }
}
