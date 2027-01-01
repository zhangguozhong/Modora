import Foundation
#if MODORA_LEGACY_CORE
import ModoraCore
#else
import ModoraModule
import ModoraRouter
import ModoraService
#endif

/// 测试脚本为每个索引生成独立标记类型。模块、应用服务都以真实 Swift 类型注册。
private final class Box<Tag> {}
@MainActor
protocol Probe: BizModule {
    static var factory: ServiceFactory {
        get
    }
    static func acquire(_ m: ModoraManager) async throws
}
final class Unit<Tag>: Probe {
    static var factory: ServiceFactory {
        ServiceFactory(Box<Tag>.self, scope: .application) {
            Box<Tag>()
        }
    }
    static func acquire(_ m: ModoraManager) async throws {
        _ = try await m.service(Box<Tag>.self)
    }
}
private struct Empty: ActionRoute {}
@RouteProvider
private enum Ops {
    @Route
    static func run(_ request: Empty) {}
}
@main
struct ScalePerformance {
    @MainActor
    static func main() async throws {
        let modules = Int(CommandLine.arguments[1])!
        let services = Int(CommandLine.arguments[2])!
        let iterations = Int(CommandLine.arguments[3])!
        let units = Array(probes.prefix(modules))
        let factories = probes.prefix(services).map {
            $0.factory
        }
        var benchmarkConfiguration = ModoraConfiguration()
        benchmarkConfiguration.diagnostics.isEnabled = false
        let m = ModoraManager(
            types: units.map {
                $0 as Any.Type
            } + [Ops.self],
            services: factories,
            configuration: benchmarkConfiguration
        )
        let scene = SceneContext()
        m.connect(scene)
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        for p in probes.prefix(services) {
            try await p.acquire(m)
        }
        try await m.perform(Empty())
        func now() -> UInt64 {
            DispatchTime.now().uptimeNanoseconds
        }
        let start = now()
        for _ in 0..<iterations {
            try await m.perform(Empty())
        }
        let perform = Double(now() - start) / Double(iterations)
        for p in units {
            m.start(p)
        }
        await m.waitUntilIdle()
        precondition(m.instances.count == modules)
        let t = now()
        m.disconnect()
        m.connect(SceneContext(id: scene.id))
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        let reconnect = now() - t
        precondition(m.instances.isEmpty && m.sceneConnectionState.isConnected)
        print(perform, reconnect)
    }
}
