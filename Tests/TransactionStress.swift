import Foundation
#if MODORA_LEGACY_CORE
import ModoraCore
#else
import ModoraRouter
import ModoraService
#endif

/// 同一窗口连续交替执行成功操作、失败操作和卸载。另一个窗口始终持有独立服务，
/// 用对象身份检测错误清理，用弱引用和清理计数检测操作结束后的残留。
private final class Local {}
private final class Temporary {}
private enum Failure: Error {
    case expected
}
private struct Submit: ActionRoute {
    let reject: Bool
    let use: @MainActor (Temporary) -> Void
    let release: @MainActor @Sendable () -> Void
}
@RouteProvider
private enum Requests {
    @Route
    static func submit(_ request: Submit, context: RouteContext) throws {
        let value = try context.resolve(Temporary.self)
        try context.onRelease(request.release)
        request.use(value)
        if request.reject {
            throw Failure.expected
        }
    }
}

@main
struct TransactionStress {
    @MainActor
    static func main() async throws {
        let count = Int(CommandLine.arguments[1])!
        let windows = Int(CommandLine.arguments[2])!
        precondition(count > 0 && windows > 1)
        let factories = [
            ServiceFactory(Local.self, scope: .scene) {
                Local()
            },
            ServiceFactory(Temporary.self, scope: .page) {
                Temporary()
            }
        ]
        let managers = (0..<windows).map { _ in
            ModoraManager(types: [Requests.self], services: factories)
        }
        var locals: [Local] = []
        for m in managers {
            locals.append(try await m.service(Local.self))
        }
        precondition(Set(locals.map(ObjectIdentifier.init)).count == windows)
        var calls = 0
        var releases = 0
        weak var last: Temporary?
        for i in 0..<count {
            let index = i % windows
            let m = managers[index]
            let entry = m.routeProviders[0]
            for reject in [false, true] {
                let request = Submit(
                    reject: reject,
                    use: {
                        last = $0
                        calls += 1
                    },
                    release: {
                        releases += 1
                    }
                )
                do {
                    try await m.perform(request)
                    precondition(!reject)
                } catch ModoraError.routeFailed(_, let error) {
                    precondition(reject && error is Failure)
                }
                await m.waitUntilIdle()
                precondition(last == nil && calls == releases)
            }
            m.unload(entry)
            await m.waitUntilIdle()
            precondition(m.disabledModuleIDs.contains(entry.id))
            m.enable(entry)
            await m.waitUntilIdle()
            let local = try await m.service(Local.self)
            precondition(local === locals[index] && !m.disabledModuleIDs.contains(entry.id))
        }
        precondition(calls == count * 2)
        print("PASS", windows, count, calls, releases)
    }
}
