import Modora
import SwiftUI

@MainActor
private protocol Message: AnyObject {
    var value: Int {
        get
    }
}
private struct Open: ModuleRoute {}

@BizModule
private final class Producer: BizModule, Message {
    static var provides: [Any.Type] {
        [Message.self]
    }
    let value = 42
}

@SubApp
private final class Consumer: SubApplication {
    var message: Message?
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Open.self) { (app: Consumer, _, _) in
                Text(String(app.message?.value ?? 0))
            }
        ]
    }

    func inject(_ services: InjectionContext) throws {
        message = try services.resolve(Message.self)
    }
}

@main
struct Compatibility {
    @MainActor
    static func main() async {
        #if compiler(>=6.3) && !MODORA_TEST_OBJC && !MODORA_TEST_CLASSLIST
        precondition(ModoraTypeRegistry.backend == .machO)
        #elseif MODORA_TEST_OBJC
        precondition(ModoraTypeRegistry.backend == .objectiveC)
        #else
        precondition(ModoraTypeRegistry.backend == .machOClassList)
        #endif
        let modora = ModoraManager()
        precondition(modora.modules.count == 2 && modora.instances.isEmpty)
        let item = modora.modules.first {
            $0.type == Producer.self
        }!
        modora.open(Open())
        await modora.waitUntilIdle()
        precondition(
            (modora.instances[ObjectIdentifier(Consumer.self)] as? Consumer)?.message?.value == 42
        )
        modora.unload(item, policy: .cascade)
        await modora.waitUntilIdle()
        precondition(modora.disabledModuleIDs.count == 2 && modora.instances.isEmpty)
        for entry in modora.modules {
            modora.enable(entry)
        }
        modora.open(Open())
        await modora.waitUntilIdle()
        precondition(modora.instances.count == 2)
        print("PASS: \(ModoraTypeRegistry.backend), routing, injection, unload, re-enable")
    }
}
