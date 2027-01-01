import Foundation
import ModoraRouter

/// 独立进程下对比同一入口反复压栈与返回。计时之外还校验访问身份、订阅和清理次数。
private struct Step: CallbackRoute {
    typealias Callbacks = (Int) -> Void
}

private final class Editor {}

@RouteProvider
private enum Editors {
    @MainActor
    static var created = 0
    @MainActor
    static var released = 0

    @Route
    static func editor(_ route: Step, context: RouteContext) throws -> Editor {
        created += 1
        try context.onRelease { released += 1 }
        return Editor()
    }
}

@main
struct RetentionProbe {
    @MainActor
    static func main() async throws {
        let iterations = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 1000
        precondition(iterations > 0)
        for retain in [false, true] {
            var configuration = ModoraConfiguration()
            configuration.diagnostics.isEnabled = false

            if retain {
                configuration.navigation.retention = .retained(maximumDepth: 1)
            }
            let manager = ModoraManager(types: [Editors.self], configuration: configuration)
            var events = 0
            let root = try await manager.open(Step()) { events += $0 }.value()
            weak var original: Editor?
            original = manager.currentPage as? Editor
            let started = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<iterations {
                _ = try await manager.openAndWait(Step())
                manager.goBack()
                await manager.waitUntilIdle()
                precondition((manager.presentationID == root) == retain)
                precondition(manager.currentRouter?.emit(Step.self, value: 1) == retain)
                precondition(manager.retainedPresentations.isEmpty)
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - started
            precondition(events == (retain ? iterations : 0))
            precondition((original != nil) == retain)
            manager.resetSession()
            await manager.waitUntilIdle()
            precondition(original == nil && Editors.created == Editors.released)
            print(
                "retained=\(retain) ns/pair=\(elapsed / UInt64(iterations)) releases=\(Editors.released)"
            )
            Editors.created = 0
            Editors.released = 0
        }
    }
}
