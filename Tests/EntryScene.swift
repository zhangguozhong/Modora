import ModoraModule
import Foundation

/// 首轮故意吞掉取消错误，框架仍须通过窗口代次和事务状态拒绝迟到的成功结果。
final class Guarded: SubApplication, SubApplicationEntryValidating {
    static var attempts = 0
    static var entered = 0
    static var launchPolicy: ModuleLaunchPolicy {
        .applicationLaunch
    }

    func validateEntry() async throws {
        Self.attempts += 1
        if Self.attempts == 1 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            precondition(Task.isCancelled)
        }
    }

    func subAppDidEnter() {
        Self.entered += 1
    }
}

@main
struct SceneProbe {
    @MainActor
    static func main() async {
        enum Interruption: CaseIterable {
            case background, replacement, signOut
        }
        for mode in Interruption.allCases {
            Guarded.attempts = 0
            Guarded.entered = 0
            let context = ApplicationContext()
            let manager = ModoraManager(
                types: [Guarded.self],
                configuration: .init(navigation: .init(timing: .whenActive)),
                applicationContext: context
            )
            context.didFinishLaunching(in: manager)
            manager.connect(SceneContext())
            manager.transition(to: .foregroundActive)
            await manager.waitUntilIdle()
            precondition(Guarded.attempts == 0)
            manager.open(manager.modules[0])
            // 以单调时间限制失败路径，避免缺失回调令测试永久挂起。
            let start = ProcessInfo.processInfo.systemUptime
            while Guarded.attempts == 0 {
                precondition(ProcessInfo.processInfo.systemUptime - start < 5)
                await Task.yield()
            }
            switch mode {
            case .background: manager.transition(to: .background)
            case .replacement: manager.attachScene(SceneContext())
            case .signOut: manager.resetSession()
            }
            await manager.waitUntilIdle()
            precondition(Guarded.entered == 0 && manager.presentationID == nil)
            manager.transition(to: .foregroundActive)
            await manager.waitUntilIdle()
            precondition(Guarded.entered == (mode == .background ? 1 : 0))
            precondition(Guarded.attempts == (mode == .background ? 2 : 1))
        }
        print("PASS prewarm, background retry, scene replacement, session reset")
    }
}
