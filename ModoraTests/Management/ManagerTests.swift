import XCTest
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService

// 宿主定义同名业务类型时，仍须正确调用子应用的注入、生命周期和页面方法。
private struct Event {}

private struct Services {}

private struct Router {}

private struct Request: ModuleRoute {
    let value: String
}

private struct MissingRoute: ModuleRoute {}

private final class Plain: SubApplication {
    var injected = false
    var entered = false
    var context: InjectionContext?
    func inject(_ context: InjectionContext) throws {
        self.context = context
        injected = true
    }

    func handle(_ event: ModuleLifecycleEvent) -> String {
        if event == .enter {
            entered = true
        }
        return ""
    }

    func home(_ router: ModuleRouter) -> String {
        "home"
    }
    static var destinations: [ModuleDestination] {
        [
            .init(Request.self) { (_: Plain, request, _) in
                request.value
            }
        ]
    }
}

private enum ProbeFailure: Error {
    case rejected
}

private final class Failing: SubApplication {
    func prepare() async throws {
        throw ProbeFailure.rejected
    }
}

private final class Headless: SubApplication {}

private final class Missing: SubApplication {
    func inject(_ context: InjectionContext) throws {
        _ = try context.resolve(Plain.self)
    }
}

final class ManagerTests: XCTestCase {
    @MainActor
    func testPlainSwiftAndIndependentLimits() async throws {
        let modora = ModoraManager(
            types: [Plain.self],
            configuration: .init(
                navigation: .init(maximumHistoryCount: 1),
                diagnostics: .init(maximumLogCount: 2)
            )
        )
        modora.open(modora.modules[0])
        await modora.waitUntilIdle()
        let instance = try XCTUnwrap(modora.instances[ObjectIdentifier(Plain.self)] as? Plain)
        XCTAssertTrue(instance.injected && instance.entered)
        XCTAssertEqual(modora.currentPage as? String, "home")
        XCTAssertThrowsError(try instance.context?.resolve(Plain.self)) { error in
            guard case ModoraError.injectionEnded = error else {
                return XCTFail()
            }
        }
        modora.open(Request(value: "one"))
        modora.open(Request(value: "two"))
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.currentPage as? String, "two")
        modora.goBack()
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.currentPage as? String, "one")
        XCTAssertFalse(modora.canGoBack)
        XCTAssertEqual(modora.logs.count, 2)
    }

    @MainActor
    func testZeroLimitsAndHeadlessModule() async {
        let modora = ModoraManager(
            types: [Headless.self, Plain.self],
            configuration: .init(
                navigation: .init(maximumHistoryCount: -1, maximumNavigationHops: 0),
                diagnostics: .init(maximumLogCount: 0)
            )
        )
        modora.open(modora.modules[0])
        modora.open(modora.modules[1])
        await modora.waitUntilIdle()
        XCTAssertNil(modora.currentPage)
        XCTAssertEqual(modora.activeModuleID, ObjectIdentifier(Headless.self))
        guard case .navigationLimitExceeded(1) = modora.lastError else {
            return XCTFail()
        }
        modora.open(modora.modules[1])
        await modora.waitUntilIdle()
        XCTAssertNil(modora.lastError)
        XCTAssertFalse(modora.canGoBack)
        XCTAssertTrue(modora.logs.isEmpty)
    }

    @MainActor
    func testErrorsRetainCauseAndLoggingCanBeDisabled() async {
        let modora = ModoraManager(
            types: [Failing.self, Missing.self, Plain.self],
            configuration: .init(diagnostics: .init(isEnabled: false))
        )
        modora.open(modora.modules[0])
        await modora.waitUntilIdle()
        guard case let .initializationFailed(module, cause) = modora.lastError else {
            return XCTFail()
        }
        XCTAssertTrue(module == Failing.self && cause is ProbeFailure)
        modora.open(modora.modules[1])
        await modora.waitUntilIdle()
        guard case let .missingService(owner, type) = modora.lastError else {
            return XCTFail()
        }
        XCTAssertTrue(owner == Missing.self && type == Plain.self)
        modora.open(MissingRoute())
        await modora.waitUntilIdle()
        guard case .routeNotFound = modora.lastError else {
            return XCTFail()
        }
        modora.open(Request(value: "ok"))
        await modora.waitUntilIdle()
        XCTAssertTrue(modora.logs.isEmpty)
        XCTAssertNil(modora.lastError)
    }
}

@MainActor
private protocol CounterService: AnyObject {
    var count: Int {
        get
    }
}
@BizModule
private final class Counter: BizModule, CounterService {
    static var provides: [Any.Type] {
        [CounterService.self]
    }
    static var retentionPolicy: ModuleRetentionPolicy {
        .whenUnused
    }
    var count = 0
    var events: [ModuleLifecycleEvent] = []
    func prepare() async throws {
        count = 1
    }

    func handle(_ event: ModuleLifecycleEvent) -> String {
        events.append(event)
        return ""
    }
}

@SubApp
private final class CounterScreen: SubApplication {
    var counter: CounterService?
    func inject(_ context: InjectionContext) throws {
        counter = try context.resolve(CounterService.self)
    }

    func home(_ router: ModuleRouter) -> Int {
        counter?.count ?? 0
    }
}

extension ManagerTests {
    @MainActor
    func testServiceDiscoveryAndDependencyProtection() async throws {
        let modora = ModoraManager()
        let service = try XCTUnwrap(modora.descriptor(for: Counter.self))
        let screen = try XCTUnwrap(modora.descriptor(for: CounterScreen.self))
        XCTAssertTrue(
            modora.bizModules.contains {
                $0.id == service.id
            }
        )
        XCTAssertFalse(
            modora.subApps.contains {
                $0.id == service.id
            }
        )
        XCTAssertTrue(modora.instances.isEmpty)
        modora.open(service)
        await modora.waitUntilIdle()
        guard case .notNavigable = modora.lastError else {
            return XCTFail()
        }
        modora.open(screen)
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.currentPage as? Int, 1)
        XCTAssertEqual((modora.instances[service.id] as? Counter)?.events, [.create])
        modora.unload(service)
        await modora.waitUntilIdle()
        guard case .unloadRejected = modora.lastError else {
            return XCTFail()
        }
        modora.unload(service, policy: .cascade)
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.disabledModuleIDs, [screen.id, service.id])
        XCTAssertTrue(modora.instances.isEmpty)
    }

    @MainActor
    func testExplicitServiceNeverChangesPage() async throws {
        let modora = ModoraManager(types: [Counter.self, Plain.self])
        modora.open(Request(value: "keep"))
        modora.start(Counter.self)
        modora.start(Counter.self)
        modora.handleMemoryPressure()
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.currentPage as? String, "keep")
        XCTAssertFalse(modora.canGoBack)
        let id = ObjectIdentifier(Counter.self)
        XCTAssertEqual((modora.instances[id] as? Counter)?.events, [.create])
        modora.resetSession()
        await modora.waitUntilIdle()
        XCTAssertNil(modora.instances[id])
    }
}

private final class OtherCounter: BizModule, CounterService {
    static var provides: [Any.Type] {
        [CounterService.self]
    }
    let count = 2
}

private final class BrokenScreen: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            .init(Request.self) { (_: BrokenScreen, _, _) -> String in
                throw ProbeFailure.rejected
            }
        ]
    }

    func inject(_ context: InjectionContext) throws {
        _ = try context.resolve(CounterService.self)
    }
}

extension ManagerTests {
    @MainActor
    func testTypedConflictsAndRecovery() async throws {
        let modora = ModoraManager(types: [
            Plain.self, Counter.self, OtherCounter.self, BrokenScreen.self
        ])
        let originalIssues = modora.configurationIssues
        XCTAssertEqual(originalIssues.count, 2)
        XCTAssertThrowsError(try modora.validateOrThrow())
        modora.open(Request(value: "conflict"))
        await modora.waitUntilIdle()
        guard case .duplicateRoute = modora.lastError else {
            return XCTFail()
        }
        modora.unload(try XCTUnwrap(modora.descriptor(for: BrokenScreen.self)))
        modora.unload(try XCTUnwrap(modora.descriptor(for: OtherCounter.self)))
        modora.open(Request(value: "resolved"))
        await modora.waitUntilIdle()
        XCTAssertTrue(modora.configurationIssues.isEmpty)
        XCTAssertNoThrow(try modora.validateOrThrow())
        XCTAssertEqual(originalIssues.count, 2)
        XCTAssertEqual(modora.currentPage as? String, "resolved")
    }

    @MainActor
    func testRouteFailureRollsBackOnlyNewInstances() async throws {
        let modora = ModoraManager(types: [Counter.self, BrokenScreen.self, Headless.self])
        let original = try XCTUnwrap(modora.descriptor(for: Headless.self))
        modora.open(original)
        modora.open(Request(value: "fail"))
        await modora.waitUntilIdle()
        guard case let .routeFailed(route, cause) = modora.lastError else {
            return XCTFail()
        }
        XCTAssertTrue(route == Request.self && cause is ProbeFailure)
        XCTAssertEqual(modora.activeModuleID, original.id)
        XCTAssertEqual(Array(modora.instances.keys), [original.id])
        XCTAssertFalse(modora.canGoBack)
    }
}

extension ManagerTests {
    @MainActor
    func testGroupedConfigurationPreservesDefaultsAndIndependentBudgets() {
        var config = ModoraConfiguration()
        XCTAssertEqual(config.navigation.maximumHistoryCount, 128)
        XCTAssertEqual(config.navigation.maximumNavigationHops, 128)
        XCTAssertEqual(config.navigation.timing, .automatic)
        XCTAssertEqual(config.navigation.retention, .rebuild)
        XCTAssertEqual(config.diagnostics.maximumLogCount, 100)
        XCTAssertTrue(config.diagnostics.isEnabled)
        XCTAssertEqual(config.notificationHistoryLimit, 128)
        XCTAssertEqual(config.timeout.systemEvent, 25)
        XCTAssertNil(config.timeout.entryValidation)
        config.timeout = .init(
            queueWait: 1,
            total: 2,
            navigationDeferral: 3,
            modulePreparation: 4,
            entryValidation: 0,
            operation: 5,
            systemEvent: 6
        )
        config.navigation = .init(
            maximumHistoryCount: -1,
            maximumNavigationHops: 0,
            timing: .whenActive
        )
        config.diagnostics = .init(isEnabled: false, maximumLogCount: -1)
        config.taskLimits.perWindow = -1
        let manager = ModoraManager(types: [], configuration: config)
        config.timeout.entryValidation = nil
        XCTAssertEqual(manager.configuration.timeout.entryValidation, 0)
        config.timeout.entryValidation = 0
        XCTAssertEqual(manager.configuration.timeout, config.timeout)
        XCTAssertEqual(
            manager.configuration.navigation,
            .init(maximumHistoryCount: 0, maximumNavigationHops: 1, timing: .whenActive)
        )
        XCTAssertEqual(
            manager.configuration.diagnostics,
            .init(isEnabled: false, maximumLogCount: 0)
        )
        XCTAssertEqual(manager.configuration.taskLimits.perWindow, 1)
        XCTAssertTrue(manager.configurationIssues.isEmpty)
        XCTAssertNoThrow(try manager.validateOrThrow())
    }

    @MainActor
    func testMetricsTrackSuccessfulInstanceAndUnload() async throws {
        let manager = ModoraManager(types: [Counter.self])
        let descriptor = try XCTUnwrap(manager.descriptor(for: Counter.self))
        XCTAssertNil(manager.startupMetrics[descriptor.id])
        manager.start(Counter.self)
        await manager.waitUntilIdle()
        let metrics = try XCTUnwrap(manager.startupMetrics[descriptor.id])
        XCTAssertGreaterThanOrEqual(metrics.totalDuration, 0)
        manager.unload(descriptor)
        await manager.waitUntilIdle()
        XCTAssertNil(manager.startupMetrics[descriptor.id])
    }
}
