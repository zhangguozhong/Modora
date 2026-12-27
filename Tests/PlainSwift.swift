import ModoraCore

// 无 UI 客户端只依赖核心库。Swift 6 客户端需显式声明业务隔离域。
@MainActor
protocol ClockReading: AnyObject {
    var value: Int {
        get
    }
}
@BizModule
@MainActor
final class ClockProvider: BizModule, ClockReading {
    static var provides: [Any.Type] {
        [ClockReading.self]
    }
    let value = 42
}

@SubApp
@MainActor
final class Report: SubApplication {
    var value = 0
    func inject(_ context: InjectionContext) throws {
        value = try context.resolve(ClockReading.self).value
    }

    func home(_ router: ModuleRouter) -> Int {
        value
    }
}

@main
struct PlainSwift {
    @MainActor
    static func main() async {
        let modora = ModoraManager()
        guard let report = modora.descriptor(for: Report.self) else {
            preconditionFailure()
        }
        modora.open(report)
        await modora.waitUntilIdle()
        precondition(modora.currentPage as? Int == 42 && modora.bizModules.count == 1)
        modora.resetSession()
        await modora.waitUntilIdle()
        precondition(modora.instances.isEmpty)
        print("PASS: ModoraCore, plain Swift")
    }
}
