import ModoraModule
import ModoraRouter
import ModoraService

// 无 UI 客户端组合模块、路由、服务三个功能库。Swift 6 客户端需显式声明业务隔离域。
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

/// 核心层传递业务原始值，不需要把数据包装为视图或控制器。
@MainActor
private final class ReportNavigator: ModuleNavigator {
    private(set) var value: Int?

    func navigate(_ change: ModuleNavigation) {
        value = change.presentation?.page as? Int
    }
}

private struct ReadClock: TypedRoute {
    typealias Output = ClockOutput
}
private struct Tick: ActionRoute {}

@RouteProvider
private enum ClockRoutes {
    @Route
    static func tick(_ request: Tick) {}

    @Route
    static func clock(_ request: ReadClock) -> ClockOutput {
        ClockOutput()
    }
}

@Injectable
@MainActor
private struct ClockOutput {
    @Injected
    var source: any ClockReading
}

/// 通过 ModoraService 声明独立服务，Swift 5 与 Swift 6 客户端共用同一声明。
@Service(scope: .session)
@MainActor
private final class Cache {}

@main
struct PlainSwift {
    @MainActor
    static func main() async throws {
        let modora = ModoraManager()
        let cache = try await modora.service(Cache.self)
        let again = try await modora.service(Cache.self)
        precondition(cache === again && modora.instances.isEmpty)
        guard let report = modora.descriptor(for: Report.self) else {
            preconditionFailure()
        }
        modora.open(report)
        await modora.waitUntilIdle()
        precondition(modora.currentPage as? Int == 42 && modora.bizModules.count == 1)
        modora.resetSession()
        await modora.waitUntilIdle()
        precondition(modora.instances.isEmpty)
        let navigator = ReportNavigator()
        let custom = ModoraManager(navigator: navigator)
        custom.open(report)
        await custom.waitUntilIdle()
        precondition(navigator.value == 42)
        precondition(
            custom.sceneConnectionState == .unconnected
                && custom.sceneActivationState == .unattached
        )
        custom.resetSession()
        await custom.waitUntilIdle()
        precondition(navigator.value == nil)
        precondition(modora.canOpen(ReadClock()))
        try await modora.perform(Tick())
        let value = try await modora.resolve(ReadClock())
        precondition(value.source.value == 42 && modora.currentPage == nil)
        modora.open(ReadClock())
        await modora.waitUntilIdle()
        precondition((modora.currentPage as? ClockOutput)?.source.value == 42)
        print("PASS: ModoraModule + ModoraRouter + ModoraService, plain Swift")
    }
}
