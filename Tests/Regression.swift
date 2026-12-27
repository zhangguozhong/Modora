import ModoraModule
import ModoraRouter
import SwiftUI
struct Forward: ModuleRoute {}

final class From: SubApplication {
    func home(_ router: ModuleRouter) -> AnyView {
        router.open(Forward())
        return AnyView(Text("StalePage"))
    }
}

final class To: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Forward.self) { (_: To, _, _) in
                Text("FinalPage")
            }
        ]
    }
}

@main
struct Regression {
    @MainActor
    static func main() async {
        let modora = ModoraManager(types: [From.self, To.self])
        modora.open(modora.modules[0])
        await modora.waitUntilIdle()
        let matched =
            modora.activeModuleID == ObjectIdentifier(To.self)
            && String(describing: modora.currentPage).contains("FinalPage")
        let found = ModoraManager().modules.count
        print("router consistency", matched, "archive", found)
        if !matched || found != 1 {
            exit(1)
        }
    }
}
