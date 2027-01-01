import Combine
import XCTest
@testable import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService

private enum ActivationFailure: Error {
    case rejected
}

private final class TransactionProvider: BizModule {
    static var provides: [Any.Type] {
        [TransactionProvider.self]
    }
    static var releases = 0
    func inject(_ context: InjectionContext) throws {
        try context.onRelease {
            Self.releases += 1
        }
    }
}

private final class TransactionPage: SubApplication {
    static var fail = false
    static var inspect: (() -> Void)?
    static var router: ModuleRouter?
    func inject(_ context: InjectionContext) throws {
        let _: TransactionProvider = try context.resolve(TransactionProvider.self)
    }

    func prepare() async throws {
        Self.inspect?()
        if Self.fail {
            throw ActivationFailure.rejected
        }
    }

    func home(_ router: ModuleRouter) -> String {
        Self.router = router
        return "ok"
    }
}

private final class FactoryValue {}

private final class FactoryConsumer: BizModule {
    static var factories: [ServiceFactory] {
        [
            .init(FactoryValue.self, scope: .application) {
                FactoryValue()
            }
        ]
    }
    var value: FactoryValue?
    func inject(_ context: InjectionContext) throws {
        value = try context.resolve(FactoryValue.self)
    }
}

private final class PreheatedPage: SubApplication {
    static var launchPolicy: ModuleLaunchPolicy {
        .sceneConnection
    }
    static var retentionPolicy: ModuleRetentionPolicy {
        .whenUnused
    }
}

final class ActivationTransactionTests: XCTestCase {
    /// 业务持有页面路由时，也不能由闭包延长事务及旧容器快照的生命周期。
    @MainActor
    func testSuccessfulTransactionDoesNotEscapeThroughRouter() async {
        let m = ModoraManager(types: [TransactionProvider.self, TransactionPage.self])
        weak var captured: OperationTransaction?
        TransactionPage.inspect = {
            captured = m.currentOperation
            XCTAssertNotNil(captured)
        }
        defer {
            TransactionPage.inspect = nil
            TransactionPage.router = nil
        }
        m.open(m.modules[1])
        await m.waitUntilIdle()
        XCTAssertEqual(m.currentPage as? String, "ok")
        XCTAssertNotNil(TransactionPage.router)
        XCTAssertNil(m.currentOperation)
        XCTAssertNil(captured)
    }

    @MainActor
    func testRollbackForgetsMetricsAndSupportsRetry() async {
        let m = ModoraManager(types: [TransactionProvider.self, TransactionPage.self])
        TransactionProvider.releases = 0
        TransactionPage.fail = true
        defer {
            TransactionPage.fail = false
            TransactionPage.router = nil
        }
        m.open(m.modules[1])
        await m.waitForCleanup()
        XCTAssertNotNil(m.lastError)
        XCTAssertTrue(m.instances.isEmpty)
        XCTAssertTrue(m.startupMetrics.isEmpty)
        XCTAssertEqual(TransactionProvider.releases, 1)
        XCTAssertNil(m.currentOperation)
        TransactionPage.fail = false
        m.open(m.modules[1])
        await m.waitUntilIdle()
        XCTAssertEqual(m.instances.count, 2)
        XCTAssertEqual(Set(m.startupMetrics.keys), Set(m.instances.keys))
        XCTAssertNil(m.lastError)
        m.destroyAllInstances()
        await m.waitForCleanup()
        XCTAssertEqual(TransactionProvider.releases, 2)
    }

    /// Combine 的同步通知可以重入管理器。尚未创建实例时也要撤回 initializing。
    @MainActor
    func testResetDuringFirstStatePublication() async {
        let m = ModoraManager(types: [TransactionProvider.self])
        let id = m.modules[0].id
        var fired = false
        let token = m.$moduleStates.sink { states in
            if !fired && states[id] == .initializing {
                fired = true
                m.resetSession()
            }
        }
        m.start(TransactionProvider.self)
        await m.waitUntilIdle()
        withExtendedLifetime(token) {
            XCTAssertTrue(fired)
            XCTAssertEqual(m.moduleStates[id], .registered)
            XCTAssertNil(m.currentOperation)
            XCTAssertTrue(m.instances.isEmpty)
        }
    }

    @MainActor
    func testServiceStoreIsOwnedByApplicationContext() async throws {
        let shared = ApplicationContext()
        let managers = [shared, shared, ApplicationContext()].map {
            ModoraManager(types: [FactoryConsumer.self], applicationContext: $0)
        }
        var values: [FactoryValue] = []
        for manager in managers {
            manager.start(FactoryConsumer.self)
            await manager.waitUntilIdle()
            values.append(
                try XCTUnwrap((manager.instances.values.first as? FactoryConsumer)?.value)
            )
        }
        XCTAssertTrue(values[0] === values[1])
        XCTAssertFalse(values[0] === values[2])
    }

    @MainActor
    func testPrewarmPinsWithoutPresentingPage() async {
        let m = ModoraManager(types: [PreheatedPage.self])
        m.connect(SceneContext())
        m.handleMemoryPressure()
        await m.waitUntilIdle()
        XCTAssertNil(m.presentationID)
        XCTAssertEqual(m.storage.pinned, [m.modules[0].id])
        XCTAssertEqual(m.instances.count, 1)
        m.disconnect()
        await m.waitForCleanup()
        XCTAssertTrue(m.storage.pinned.isEmpty)
    }

    func testTraversalDirectionIncludesRootAndTerminatesOnCycles() {
        let a = ObjectIdentifier(TransactionPage.self)
        let b = ObjectIdentifier(TransactionProvider.self)
        let c = ObjectIdentifier(FactoryConsumer.self)
        var graph = DependencyGraph()
        graph.record(a, dependencies: [b])
        graph.record(b, dependencies: [c])
        graph.record(c, dependencies: [b])
        XCTAssertEqual(graph.transitiveConsumers(of: [a]), [a])
        XCTAssertEqual(graph.transitiveProviders(of: [a]), [a, b, c])
        XCTAssertEqual(graph.transitiveProviders(of: [b]), [b, c])
        XCTAssertEqual(graph.transitiveConsumers(of: [c]), [a, b, c])
    }
}
