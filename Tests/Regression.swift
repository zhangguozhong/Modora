import Foundation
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
        if let path = ProcessInfo.processInfo.environment["MODORA_MANIFEST"] {
            let report = ModoraTypeRegistry.snapshot
            precondition(report.issues.isEmpty)
            try! report.registrationNames.joined(separator: "\n").write(
                toFile: path,
                atomically: true,
                encoding: .utf8
            )
        }
        let found = ModoraManager().modules.count
        print("router consistency", matched, "archive", found)
        if !matched || found != 1 {
            exit(1)
        }
    }
}
