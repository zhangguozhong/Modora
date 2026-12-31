// 独立编译公开契约和业务调用方，防止 @testable 或同一模块掩盖访问控制问题。
import Foundation
import ModoraRouter
import CallbackContracts
struct Fail: CallbackRoute { typealias Callbacks = () -> Void }
@MainActor
enum Hooks {
    static var old: ModuleRouter?
    static var rejectedRouter: ModuleRouter?
    static var count = 0
}
@RouteProvider
enum Pages {
    @Route
    static func single(_ route: Single, router: ModuleRouter) -> ModuleRouter {
        Hooks.count += 1
        precondition(!router.emit(Single.self, value: "early"))
        return router
    }
    @Route
    static func named(_ route: Multi, router: ModuleRouter) -> ModuleRouter { router }
    @Route
    static func events(_ route: Events, router: ModuleRouter) -> ModuleRouter { router }
    @Route
    static func rejecting(_ route: Fail, router: ModuleRouter) throws -> ModuleRouter {
        Hooks.rejectedRouter = router
        precondition(!router.emit(Fail.self))
        precondition(Hooks.old?.emit(Single.self, value: "bad") == false)
        throw CancellationError()
    }
}
final class Probe { var n = 0 }
@main
struct Run {
    @MainActor
    static func main() async throws {
        let a = ModoraManager(types: [Pages.self]), b = ModoraManager(types: [Pages.self])
        for target in [a, b] {
            target.connect(SceneContext())
            target.transition(to: .foregroundActive)
            await target.waitUntilIdle()
        }
        var log = [String]()
        func current(_ m: ModoraManager) -> ModuleRouter { m.currentRouter! }
        let t = a.open(Single()) { v in log.append(v.uppercased()) }
        _ = try await t.value()
        let r = current(a)
        precondition(r.emit(Single.self, value: "a"))
        Hooks.old = r
        do {
            _ = try await a.open(Fail()) { fatalError() }.value()
            fatalError()
        } catch {}
        precondition(!Hooks.rejectedRouter!.emit(Fail.self))
        precondition(r.emit(Single.self, value: "b"))
        print("rollback OK", log)
        let q = r.open(
            Multi(),
            callbacks: .init(
                change: { log.append($0 ?? "nil") },
                refresh: { log.append("refresh") }
            )
        )
        _ = try await q.value()
        t.cancel()
        let m = current(a)
        precondition(!r.emit(Single.self, value: "stale"))
        precondition(m.emit(Multi.self, callback: \.change, value: nil))
        precondition(m.emit(Multi.self, callback: \.refresh))
        precondition(!m.emit(Single.self, value: "wrong"))
        let e = b.open(Events()) { event in
            switch event {
            case .done(let n): log.append(String(n))
            case .failed: fatalError()
            }
            precondition(!m.emit(Multi.self, callback: \.refresh))
            precondition(!current(b).emit(Events.self, value: .failed))
        }
        _ = try await e.value()
        precondition(current(b).emit(Events.self, value: .done(42)))
        precondition(log == ["A", "B", "nil", "refresh", "42"])
        a.goBack()
        await a.waitUntilIdle()
        precondition(!current(a).emit(Single.self, value: "history"))
        precondition(!m.emit(Multi.self, callback: \.refresh))
        print("typed callbacks/windows/reentry/history OK", log)
        let stale = current(b)
        b.resetSession()
        precondition(!stale.emit(Events.self, value: .failed))
        await b.waitUntilIdle()
        let count = Hooks.count
        a.open(Single()) { _ in fatalError() }
        a.open(Single()) { log.append($0) }
        await a.waitUntilIdle()
        precondition(Hooks.count == count + 2)
        precondition(current(a).emit(Single.self, value: "last") && log.last == "last")
        print("unmerged OK")
        var handles = [NavigationRequest]()
        var probes = [() -> Bool]()
        // 故意保留所有请求句柄，验证闭包的存活期与句柄无关。
        let iterations = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 300
        for i in 0..<iterations {
            let target = i % 2 == 0 ? a : b
            let p = Probe()
            probes.append({ [weak p] in p == nil })
            let x = target.open(Single()) { _ in p.n += 1 }
            handles.append(x)
            if i % 3 == 0 {
                x.cancel()
                continue
            }
            _ = try await x.value()
            let page = current(target)
            precondition(page.emit(Single.self, value: "ok") && p.n == 1)
            if i % 3 == 1 {
                x.cancel()
                x.cancel()
                precondition(!page.emit(Single.self, value: "late"))
            }
        }
        a.resetSession()
        b.disconnect()
        await a.waitUntilIdle()
        await b.waitUntilIdle()
        withExtendedLifetime(handles) {
            print("released", probes.filter { $0() }.count, "of", handles.count)
            precondition(probes.allSatisfy { $0() })
        }
    }
}
