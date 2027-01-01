import Foundation
#if MODORA_LEGACY_CORE
import ModoraCore
#else
import ModoraModule
#endif

/// 用同一份代码链接两版核心库。通过实际生命周期回调计数验证测量没有跳过阶段。
@MainActor
private final class Probe: SubApplication {
    var activations = 0
    func sceneDidBecomeActive() {
        activations += 1
    }
}

@main
struct ScenePerformance {
    @MainActor
    static func main() async {
        let count = Int(CommandLine.arguments[1])!
        var benchmarkConfiguration = ModoraConfiguration()
        benchmarkConfiguration.diagnostics.isEnabled = false
        let m = ModoraManager(types: [Probe.self], configuration: benchmarkConfiguration)
        let other = ModoraManager(types: [Probe.self])
        let scene = SceneContext()
        let entry = m.descriptor(for: Probe.self)!
        other.connect(SceneContext())
        other.transition(to: .foregroundActive)
        other.open(entry)
        await other.waitUntilIdle()
        let token = other.presentationID
        m.connect(scene)
        m.open(entry)
        await m.waitUntilIdle()
        let probe = m.instances[entry.id] as! Probe
        func now() -> UInt64 {
            DispatchTime.now().uptimeNanoseconds
        }
        var start = now()
        for _ in 0..<count {
            m.transition(to: .foregroundActive)
            m.transition(to: .foregroundInactive)
            m.transition(to: .background)
        }
        await m.waitUntilIdle()
        let burst = Double(now() - start) / Double(3 * count)
        precondition(probe.activations == count && m.sceneActivationState == .background)
        start = now()
        for _ in 0..<count {
            m.transition(to: .foregroundActive)
            await m.waitUntilIdle()
            m.transition(to: .background)
            await m.waitUntilIdle()
        }
        let serial = Double(now() - start) / Double(2 * count)
        precondition(probe.activations == count * 2)
        start = now()
        for _ in 0..<count {
            m.disconnect()
            m.connect(SceneContext(id: scene.id))
            m.transition(to: .foregroundActive)
            await m.waitUntilIdle()
        }
        let reconnect = Double(now() - start) / Double(count)
        precondition(
            m.lifecycleSnapshot.scene == scene && m.sceneActivationState == .foregroundActive
        )
        precondition(m.instances.isEmpty && token != nil && other.presentationID == token)
        print(burst, serial, reconnect)
    }
}
