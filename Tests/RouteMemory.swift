import Darwin
import Foundation
#if MODORA_LEGACY_CORE
import ModoraCore
#else
import ModoraRouter
#endif

/// 仅记录弱引用。统计器不会持有被测对象，也不参与框架的释放逻辑。
private final class WeakComponent {
    weak var value: Component?
    init(_ value: Component) {
        self.value = value
    }
}

private final class Component: NSObject, RouteScopeObject {}
private struct Build: TypedRoute {
    typealias Output = Component
    let release: @MainActor @Sendable () -> Void
}

@RouteProvider
private enum Factory {
    @Route
    static func make(_ request: Build, context: RouteContext) throws -> Component {
        try context.onRelease(request.release)
        return Component()
    }
}

@main
struct RouteMemory {
    // 进程分配器正在使用的字节数与 RSS 高水位不同。后者可能包含尚未归还系统的空闲页。
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }

    @MainActor
    static func main() async throws {
        guard CommandLine.arguments.count == 3, let count = Int(CommandLine.arguments[1]),
            let rounds = Int(CommandLine.arguments[2]), count > 0, rounds > 0
        else {
            fatalError("请输入正数组件数与批次")
        }
        let start = heap()
        var benchmarkConfiguration = ModoraConfiguration()
        benchmarkConfiguration.diagnostics.isEnabled = false
        benchmarkConfiguration.navigation.maximumHistoryCount = 0
        let manager = ModoraManager(
            types: [Factory.self],
            configuration: benchmarkConfiguration
        )
        let initial = heap() - start
        // 预热元数据、调度器及第一次注册，循环中只保留一批组件。
        _ = try await manager.resolve(Build {})
        await manager.waitUntilIdle()
        let idle = heap()
        var peak = 0
        var releases = 0
        var firstIdle = 0
        for round in 1...rounds {
            do {
                var batch: [Component] = []
                for _ in 0..<count {
                    batch.append(
                        try await manager.resolve(
                            Build {
                                releases += 1
                            }
                        )
                    )
                }
                peak = max(peak, heap() - idle)
                let refs = batch.map(WeakComponent.init)
                batch.removeAll()
                await manager.waitUntilIdle()
                precondition(
                    refs.allSatisfy {
                        $0.value == nil
                    }
                )
                precondition(releases == round * count)
            }
            if round == 1 {
                firstIdle = heap()
            }
        }
        let growth = heap() - firstIdle
        var info = rusage()
        precondition(getrusage(RUSAGE_SELF, &info) == 0)
        print(initial, peak, info.ru_maxrss, growth, releases)
    }
}
