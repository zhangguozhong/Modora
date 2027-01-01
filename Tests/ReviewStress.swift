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
                configuration: .init(navigation: .init(maximumHistoryCount: 0))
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
        // 同一窗口批量提交，审核全部暂停后撤销一半，再完成共享条件。
        for (manager, check) in fixtures {
            var grants = 0
            var continuation: CheckedContinuation<Bool, Never>?
            var options = RouteReviewOptions()
            options.order = .submissionOrder
            options.coordinate(RouteRequirement("session")) {
                grants += 1
                return await withCheckedContinuation { continuation = $0 }
            }
            manager.setRouteInterceptors([check], options: options)
            for round in 0..<max(1, count / windows / 8) {
                weak var probe: NSObject?
                do {
                    let payload = NSObject()
                    probe = payload
                    check.ready = false
                    let requests = (0..<8).map { _ in manager.submit(Waiting(payload: payload)) }
                    await manager.waitUntilIdle()
                    while continuation == nil && !requests[0].isFinished { await Task.yield() }
                    guard let signal = continuation else { fatalError("missing shared login") }
                    continuation = nil
                    for i in requests.indices where i.isMultiple(of: 2) { requests[i].cancel() }
                    check.ready = true
                    signal.resume(returning: true)
                    // 恢复 continuation 仅唤醒共享任务。队列空闲时，登录任务可能仍未回队。
                    // 按提交顺序等待最后一个未取消请求交付，再断言整批请求都已结算。
                    guard let last = requests.last else { fatalError("empty batch") }
                    _ = try await last.value()
                    await manager.waitUntilIdle()
                    precondition(grants == round + 1)
                    for (i, request) in requests.enumerated() {
                        precondition(request.isFinished)
                        do {
                            _ = try await request.value()
                            precondition(!i.isMultiple(of: 2))
                        } catch is CancellationError { precondition(i.isMultiple(of: 2)) }
                    }
                    manager.destroyAllInstances()
                    await manager.waitUntilIdle()
                }
                for _ in 0..<100 where probe != nil { await Task.yield() }
                precondition(probe == nil)
            }
        }
        print("PASS: coordinated groups, cancellation and payload release")
        print("PASS: \(count) route reviews in \(windows) windows")
    }
}
