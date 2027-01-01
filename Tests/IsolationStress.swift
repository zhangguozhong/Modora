import ModoraModule

/// 每个窗口让第一次校验永久挂起，后续尝试不得再创建实例。测试末尾显式恢复 SDK 回调。
private final class Delayed: SubApplication, SubApplicationEntryValidating {
    static var pending: [CheckedContinuation<Void, Never>] = []
    static var destroyed = 0
    func validateEntry() async throws {
        await withCheckedContinuation { continuation in
            Self.pending.append(continuation)
        }
    }
    func moduleWillDestroy() {
        Self.destroyed += 1
    }
}
private final class Healthy: SubApplication {}

@main
struct IsolationStress {
    @MainActor
    static func main() async {
        let rounds = Int(CommandLine.arguments[1])!
        let windows = Int(CommandLine.arguments[2])!
        precondition(rounds > 1 && windows > 0)
        var configuration = ModoraConfiguration(timeout: .init(entryValidation: 0.1))
        configuration.taskLimits.perModule = 1
        var capacity = 0
        let managers = (0..<windows).map { _ in
            let manager = ModoraManager(
                types: [Delayed.self, Healthy.self],
                configuration: configuration
            )
            manager.onDiagnosticEvent = { event in
                if event.cancellationReason == .capacity {
                    capacity += 1
                }
            }
            return manager
        }
        for _ in 0..<rounds {
            for manager in managers {
                manager.open(manager.modules[0])
            }
            for manager in managers {
                await manager.waitUntilIdle()
            }
        }
        precondition(Delayed.pending.count == windows && Delayed.destroyed == 0)
        precondition(capacity == windows * (rounds - 1))
        for manager in managers {
            manager.open(manager.modules[1])
            await manager.waitUntilIdle()
            precondition(manager.activeModuleID == manager.modules[1].id)
            precondition(manager.diagnosticSnapshot().drainingTasks.values.first?.count == 1)
        }
        for wait in Delayed.pending {
            wait.resume()
        }
        Delayed.pending.removeAll()
        for manager in managers {
            await manager.waitForCleanup()
            precondition(manager.diagnosticSnapshot().drainingTasks.isEmpty)
        }
        precondition(Delayed.destroyed == windows)
        print(
            "PASS: \(rounds * windows) requests, \(capacity) bounded retries, \(Delayed.destroyed) releases"
        )
    }
}
