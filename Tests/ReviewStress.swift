import Foundation
import ModoraRouter

private struct Waiting: ModuleRoute {
    let payload: NSObject
}

@RouteProvider
private enum Destinations {
    @Route
    static func wait(_ route: Waiting) -> Int { 1 }
}

@MainActor
private final class Check: RouteInterceptor {
    var ready = false
    var ticket: RouteSuspension?
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        ready ? .allow : .suspend(RouteRequirement("session"))
    }
}

/// 每轮换一个窗口，暂停后交替恢复、取消和撤销会话。切换前检查有效载荷是否已释放。
@main
struct ReviewStress {
    @MainActor
    static func main() async throws {
        let count = Int(CommandLine.arguments[1])!
        let windows = Int(CommandLine.arguments[2])!
        let fixtures = (0..<windows).map { _ in
            let manager = ModoraManager(
                types: [Destinations.self],
                configuration: .init(maximumHistoryCount: 0)
            )
            let check = Check()
            manager.setRouteInterceptors([check]) { check.ticket = $0 }
            return (manager, check)
        }
        for index in 0..<count {
            let (manager, check) = fixtures[index % windows]
            weak var probe: NSObject?
            do {
                let payload = NSObject()
                probe = payload
                check.ready = false
                check.ticket = nil
                let request = manager.submit(Waiting(payload: payload))
                while check.ticket == nil && !request.isFinished { await Task.yield() }
                guard let ticket = check.ticket else { fatalError("missing ticket") }
                switch index % 3 {
                case 0:
                    check.ready = true
                    precondition(ticket.resume())
                    _ = try await request.value()
                case 1: request.cancel()
                default: manager.resetSession()
                }
                precondition(request.isFinished && !ticket.resume() && !ticket.cancel())
                manager.destroyAllInstances()
                await manager.waitUntilIdle()
                let snapshot = manager.diagnosticSnapshot()
                precondition(snapshot.scopeCount == 0 && snapshot.pendingCommands == 0)
            }
            for _ in 0..<100 where probe != nil { await Task.yield() }
            precondition(probe == nil)
        }
        print("PASS: \(count) route reviews in \(windows) windows")
    }
}
