import Foundation
#if MODORA_LEGACY_CORE
import ModoraCore
#else
import ModoraModule
import ModoraRouter
#endif

/// 操作体留空，隔离框架调度与上下文开销。
struct Run: ActionRoute {}
@RouteProvider
enum Actions {
    @Route
    static func run(_ request: Run) {}
}
final class App: SubApplication {}
@main
struct Bench {
    @MainActor
    static func main() async throws {
        var benchmarkConfiguration = ModoraConfiguration()
        benchmarkConfiguration.diagnostics.isEnabled = false
        let m = ModoraManager(
            types: [Actions.self, App.self],
            configuration: benchmarkConfiguration
        )
        let item = m.descriptor(for: App.self)!
        let id = SceneContext().id
        func now() -> UInt64 {
            DispatchTime.now().uptimeNanoseconds
        }
        func cycle() {
            m.disconnect()
            m.connect(SceneContext(id: id))
            m.transition(to: .foregroundActive)
        }
        m.connect(SceneContext(id: id))
        m.transition(to: .foregroundActive)
        try await m.perform(Run())
        var times = [Double]()
        // 默认仅累计总时长。传入次数时额外输出单次延迟的最近秩 P95 和 P99。
        let detailed = CommandLine.arguments.count > 1
        let n = detailed ? Int(CommandLine.arguments[1])! : 1000
        precondition(n > 0)
        // 依次测量无页面操作、前后台切换、空闲重连、已有子应用重连。
        // 最后一项在计时前恢复页面，避免把页面首次打开计入断开与重连耗时。
        for mode in 0..<4 {
            var samples: [UInt64] = []
            if detailed {
                samples.reserveCapacity(n)
            }
            var elapsed: UInt64 = 0
            for _ in 0..<n {
                if mode == 3 {
                    m.open(item)
                    await m.waitUntilIdle()
                    precondition(m.instances.count == 1)
                }
                let t = now()
                switch mode {
                case 0: try await m.perform(Run())
                case 1:
                    m.transition(to: .foregroundInactive)
                    m.transition(to: .foregroundActive)
                    await m.waitUntilIdle()
                default:
                    cycle()
                    await m.waitUntilIdle()
                }
                let duration = now() - t
                elapsed += duration
                if detailed {
                    samples.append(duration)
                }
            }
            times.append(Double(elapsed) / Double(n))
            if detailed {
                samples.sort()
                print(mode, samples[(95 * n - 1) / 100], samples[(99 * n - 1) / 100])
            }
        }
        print(times[0], times[1], times[2], times[3])
    }
}
