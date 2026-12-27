import SwiftUI
import ModoraModule
import ModoraRouter
import ModoraService

@Registered
final class NonApp {}
protocol A {}

protocol B {}

final class Left: SubApplication, A {
    static var provides: [Any.Type] {
        [A.self]
    }

    func inject(_ services: InjectionContext) throws {
        _ = try services.resolve(B.self)
    }
}

final class Right: SubApplication, B {
    static var provides: [Any.Type] {
        [B.self]
    }

    func inject(_ services: InjectionContext) throws {
        _ = try services.resolve(A.self)
    }
}

final class Broken: SubApplication {
    func inject(_ services: InjectionContext) throws {
        _ = try services.resolve(Membership.self)
        _ = try services.resolve(A.self)
    }
}

final class Duplicate: SubApplication, Membership {
    let points = 0
    static var provides: [Any.Type] {
        [Membership.self]
    }
}

final class Conflict: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Station.self) { (_: Conflict, _, _) in
                Text("Conflict")
            }
        ]
    }
}

struct Unknown: ModuleRoute {}

@main
struct Verify {
    @MainActor
    static func main() async {
        let modora = ModoraManager()
        precondition(
            ModoraTypeRegistry.types().contains {
                $0 == NonApp.self
            }
        )
        precondition(
            !modora.modules.contains {
                $0.type == NonApp.self
            }
        )
        #if EXTRA
        precondition(
            modora.modules.contains {
                $0.type == TemporaryFeature.self
            }
        )
        #endif
        precondition(modora.instances.isEmpty)
        let notes = modora.modules.first {
            $0.type == Notes.self
        }!
        let wallet = modora.modules.first {
            $0.type == Wallet.self
        }!
        let radio = modora.modules.first {
            $0.type == Radio.self
        }!
        modora.open(notes)
        await modora.waitUntilIdle()
        if let error = modora.lastError {
            fatalError(error.localizedDescription)
        }
        let creates = modora.logs.reversed().filter {
            $0.hasSuffix("创建")
        }
        precondition(
            creates.map {
                String($0.split(separator: " ")[1])
            } == ["Wallet", "Radio", "Notes"]
        )
        // 保留弱引用，既验证重开时复用原实例，又避免测试自身干扰销毁。
        let firstInstance = { [weak first = modora.instances[notes.id]] in
            first
        }
        modora.open(notes)
        await modora.waitUntilIdle()
        precondition(
            modora.logs.filter {
                $0.contains("Notes  进入")
            }.count == 1
        )
        modora.open(Station(name: "Test"))
        await modora.waitUntilIdle()
        precondition(
            modora.activeModuleID == radio.id
                && (modora.instances[radio.id] as? Radio)?.title == "Test"
        )
        modora.open(Station(name: "Second"))
        await modora.waitUntilIdle()
        precondition((modora.instances[radio.id] as? Radio)?.title == "Second")
        modora.open(NoteDraft(title: "Test"))
        await modora.waitUntilIdle()
        precondition(
            modora.activeModuleID == notes.id && modora.instances[notes.id] === firstInstance()
                && modora.currentPage != nil
        )
        modora.open(Unknown())
        await modora.waitUntilIdle()
        precondition(modora.lastError != nil && modora.activeModuleID == notes.id)
        modora.connect(SceneContext(id: "test"))
        modora.transition(to: .background)
        modora.setPaused(true)
        await modora.waitUntilIdle()
        modora.connect(SceneContext(id: "test"))
        modora.transition(to: .background)
        modora.setPaused(true)
        await modora.waitUntilIdle()
        modora.open(wallet)
        await modora.waitUntilIdle()
        precondition(
            modora.activeModuleID == notes.id
                && modora.logs.filter {
                    $0.contains("进入后台")
                }.count == 3
        )
        modora.setPaused(false)
        modora.transition(to: .foregroundActive)
        await modora.waitUntilIdle()
        modora.destroyInstance(wallet)
        await modora.waitUntilIdle()
        precondition(modora.lastError != nil && modora.instances.count == 3)
        modora.destroyAllInstances()
        await modora.waitUntilIdle()
        precondition(
            firstInstance() == nil && modora.instances.isEmpty && modora.currentPage == nil
        )
        let destroyed = modora.logs.reversed().filter {
            $0.hasSuffix("销毁")
        }
        precondition(
            destroyed.map {
                String($0.split(separator: " ")[1])
            } == ["Notes", "Radio", "Wallet"]
        )
        modora.open(notes)
        await modora.waitUntilIdle()
        precondition(modora.instances.count == 3)
        let cycle = ModoraManager(types: [Left.self, Right.self])
        cycle.open(cycle.modules[0])
        await cycle.waitUntilIdle()
        precondition(
            cycle.lastError?.localizedDescription.contains("Left → Right → Left") == true
                && cycle.instances.isEmpty
        )
        let missing = ModoraManager(types: [Broken.self, Wallet.self, NonApp.self])
        missing.open(missing.modules[0])
        await missing.waitUntilIdle()
        precondition(
            missing.lastError?.localizedDescription.contains("缺少服务") == true
                && missing.instances.isEmpty
        )
        precondition(
            ModoraManager(types: [Wallet.self, Duplicate.self]).lastError?.localizedDescription
                .contains("重复服务") == true
        )
        precondition(
            ModoraManager(types: [Radio.self, Conflict.self]).lastError?.localizedDescription
                .contains("重复路由") == true
        )
        print("PASS: \(modora.modules.count) modules, injection, routes, lifecycle, graph errors")
    }
}
