import ModoraModule
import ModoraService

/// 每轮构造两次候选页，先拒绝、再成功、最后返回。每个窗口独立统计实例、页面与清理回调。
@MainActor
private final class Monitor {
    enum Failure: Error {
        case denied
    }
    var reject = true
    var entered = 0
    var exited = 0
    var released = 0
    weak var live: Target?
    weak var candidate: Content?
}
private final class Source: SubApplication {}
private final class Content {}
private final class Target: SubApplication, SubApplicationEntryValidating {
    static var retentionPolicy: ModuleRetentionPolicy {
        .afterExit
    }
    private var monitor: Monitor?
    func inject(_ context: InjectionContext) throws {
        let meter = try context.resolve(Monitor.self)
        monitor = meter
        meter.live = self
        try context.onRelease {
            meter.released += 1
        }
    }
    func home(_ router: ModuleRouter) -> Content {
        let content = Content()
        monitor?.candidate = content
        return content
    }
    func validateEntry() async throws {
        await Task.yield()
        guard monitor?.reject == false else {
            throw Monitor.Failure.denied
        }
    }
    func subAppDidEnter() {
        monitor?.entered += 1
    }
    func subAppDidExit() {
        monitor?.exited += 1
    }
}

@main
struct EntryStress {
    @MainActor
    static func main() async {
        let count = Int(CommandLine.arguments[1])!
        let windows = Int(CommandLine.arguments[2])!
        precondition(count > 0 && windows > 0)
        let pairs = (0..<windows).map { _ in
            let meter = Monitor()
            let manager = ModoraManager(
                types: [Source.self, Target.self],
                services: [
                    ServiceFactory(Monitor.self, scope: .scene) {
                        meter
                    }
                ]
            )
            manager.open(manager.modules[0])
            return (manager, meter)
        }
        for (manager, _) in pairs {
            await manager.waitUntilIdle()
        }
        for round in 1...count {
            for (manager, meter) in pairs {
                meter.reject = true
                manager.open(manager.modules[1])
            }
            for (manager, meter) in pairs {
                await manager.waitUntilIdle()
                precondition(manager.activeModuleID == manager.modules[0].id && !manager.canGoBack)
                precondition(
                    meter.live == nil && meter.candidate == nil && meter.released == round * 2 - 1
                )
                meter.reject = false
                manager.open(manager.modules[1])
            }
            for (manager, meter) in pairs {
                await manager.waitUntilIdle()
                precondition(meter.entered == round && meter.candidate != nil)
                manager.goBack()
            }
            for (manager, meter) in pairs {
                await manager.waitForCleanup()
                precondition(meter.exited == round && meter.released == round * 2)
                precondition(meter.live == nil && meter.candidate == nil)
            }
        }
        print(
            "PASS: \(windows) windows, \(count * windows) denials, \(count * windows) returns, \(2 * count * windows) releases"
        )
    }
}
