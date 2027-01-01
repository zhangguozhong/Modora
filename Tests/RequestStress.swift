import Foundation
import ModoraRouter

private struct Select: ResultRoute {
    typealias Result = Int
    var payload: NSObject? = nil
}

@RouteProvider
private enum Screens {
    @Route
    static func select(_ route: Select, router: ModuleRouter) -> ModuleRouter { router }
}

/// 每一轮先撤销尚未执行的请求，再完成真正交互。弱引用用于验证取消后立即释放输入。
@main
struct RequestStress {
    @MainActor
    static func main() async throws {
        let count = Int(CommandLine.arguments[1])!
        let windows = Int(CommandLine.arguments[2])!
        precondition(count > 0 && windows > 0)
        let managers = (0..<windows).map { _ in
            ModoraManager(
                types: [Screens.self],
                configuration: .init(navigation: .init(maximumHistoryCount: 0))
            )
        }
        for i in 0..<count {
            let manager = managers[i % windows]
            weak var probe: NSObject?
            do {
                let payload = NSObject()
                probe = payload
                let request = manager.submit(Select(payload: payload))
                request.cancel()
                precondition(request.isFinished)
            }
            precondition(probe == nil)
            let task = Task { try await manager.openForResult(Select()) }
            let previous = manager.presentationID
            while previous == manager.presentationID { await Task.yield() }
            let router = manager.currentPage as! ModuleRouter
            precondition(router.finish(Select.self, returning: i))
            precondition(!router.finish(Select.self, returning: i))
            let value = try await task.value
            precondition(value == i)
        }
        for manager in managers {
            manager.destroyAllInstances()
            await manager.waitUntilIdle()
            let snapshot = manager.diagnosticSnapshot()
            precondition(
                snapshot.scopeCount == 0 && snapshot.pendingCommands == 0
                    && manager.presentationID == nil
            )
        }
        print("PASS: \(count) navigation results and cancellations, \(windows) isolated managers")
    }
}
