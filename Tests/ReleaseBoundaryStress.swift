import Foundation
#if MODORA_LEGACY_CORE
import ModoraCore
#else
import ModoraModule
import ModoraService
#endif

/// 三层应用级对象用于验证共享父对象在原始窗口离开后仍能保护最底层缓存。
private final class Leaf {}
private final class Branch {
    let leaf: Leaf
    init(_ leaf: Leaf) {
        self.leaf = leaf
    }
}
private final class Root {
    let branch: Branch
    init(_ branch: Branch) {
        self.branch = branch
    }
}
private final class Unexpected: BizModule {}

/// 常驻实例跨登录保留，因此只撤销实例身份无法通过此测试。普通 Task 必须同时
/// 继承创建时的会话代次，且旧任务恢复时不能影响新登录。
private final class Resident: BizModule {
    static var lifetime: ModuleLifetime {
        .application
    }
    static weak var manager: ModoraManager?
    private var gate: AsyncStream<Void>.Continuation?
    private var child: Task<Void, Never>?

    func moduleDidCreate() {
        guard let manager = Self.manager else {
            preconditionFailure()
        }
        let stream = AsyncStream<Void> {
            self.gate = $0
        }
        child = Task { @MainActor [weak manager] in
            for await _ in stream {
                manager?.start(Unexpected.self)
            }
        }
    }

    func resumeOldTask() async {
        precondition(gate != nil && child != nil)
        gate?.yield(())
        gate?.finish()
        await child?.value
        child = nil
        gate = nil
    }

    func moduleWillDestroy() {
        Self.manager?.start(Unexpected.self)
    }
}

@main
private struct ReleaseBoundaryStress {
    @MainActor
    static func main() async throws {
        guard let input = CommandLine.arguments.dropFirst().first,
            let rounds = Int(input), rounds > 0
        else {
            preconditionFailure("请传入正整数轮数")
        }
        let context = ApplicationContext()
        let services = [
            ServiceFactory(Leaf.self, scope: .application) {
                Leaf()
            },
            ServiceFactory(Branch.self, scope: .application) { resolver in
                Branch(try resolver.resolve(Leaf.self))
            },
            ServiceFactory(Root.self, scope: .application) { resolver in
                Root(try resolver.resolve(Branch.self))
            }
        ]
        func window() -> ModoraManager {
            ModoraManager(
                types: [Resident.self, Unexpected.self],
                services: services,
                configuration: .init(diagnostics: .init(isEnabled: false)),
                applicationContext: context
            )
        }
        let first = window()
        let second = window()
        second.connect(SceneContext())
        second.transition(to: .foregroundActive)
        for round in 0..<rounds {
            // 交换窗口身份，分别覆盖无 Scene 和已经连接的场景。
            let (a, b) = round.isMultiple(of: 2) ? (first, second) : (second, first)
            Resident.manager = a
            weak var previous: Resident?
            weak var cached: Leaf?
            do {
                a.start(Resident.self)
                await a.waitUntilIdle()
                guard let resident = a.instances[ObjectIdentifier(Resident.self)] as? Resident
                else {
                    preconditionFailure()
                }
                previous = resident
                let root = try await a.service(Root.self)
                let shared = try await b.service(Root.self)
                precondition(root === shared)
                cached = root.branch.leaf
                a.resetSession()
                await a.waitForCleanup()
                precondition(a.instances[ObjectIdentifier(Resident.self)] === resident)
                await resident.resumeOldTask()
                await a.waitUntilIdle()
                precondition(a.instances.count == 1)
                a.destroyAllInstances()
                await a.waitForCleanup()
                precondition(a.instances.isEmpty)
                context.releaseUnusedServices()
                let leaf = try await b.service(Leaf.self)
                precondition(leaf === shared.branch.leaf)
            }
            b.destroyAllInstances()
            await b.waitForCleanup()
            context.releaseUnusedServices()
            precondition(previous == nil && cached == nil)
        }
        print("PASS: \(rounds) rounds of session isolation and transitive cache cleanup")
    }
}
