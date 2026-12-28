import XCTest
@testable import ModoraCore
import ModoraModule

private final class FirstBatch: BizModule {
    var prepares = 0
    var onPrepare: (() -> Void)?
    var onDestroy: (() -> Void)?

    func prepare() async throws {
        await Task.yield()
        onPrepare?()
        prepares += 1
    }

    func moduleWillDestroy() {
        onDestroy?()
    }
}

private final class SecondBatch: BizModule {
    var prepares = 0

    func prepare() async throws {
        await Task.yield()
        prepares += 1
    }
}

@MainActor
private final class ServiceProbe: TransactionParticipant {
    var events: [String] = []

    func commit(in manager: ModoraManager) {
        events.append("commit")
    }

    func rollback(in manager: ModoraManager) {
        events.append("rollback")
    }
}

final class TransactionParticipantTests: XCTestCase {
    /// 首页构造可能在第一次 prepare 后再发现新提供者。两次准备之间即使计划已空，
    /// 也要保留第一批的创建起点和依赖信息，供级联卸载与最终回滚使用。
    @MainActor
    func testAdditionalBatchRetainsCheckpointAndCascadeDependencies() async throws {
        let manager = ModoraManager(types: [FirstBatch.self, SecondBatch.self])
        let operation = OperationTransaction(
            root: ObjectIdentifier(Self.self),
            intent: .start,
            manager: manager
        )
        manager.currentOperation = operation
        defer {
            manager.currentOperation = nil
        }
        try await operation.prepare(in: manager)
        XCTAssertNil(operation.moduleParticipant)
        XCTAssertNil(operation.serviceParticipant)
        let first = try XCTUnwrap(
            manager.buildInitializationPlan(for: manager.modules[0], transaction: operation)
                as? FirstBatch
        )
        XCTAssertTrue(operation.hasPendingInstances)
        try await operation.prepare(in: manager)
        XCTAssertFalse(operation.hasPendingInstances)
        let second = try XCTUnwrap(
            manager.buildInitializationPlan(for: manager.modules[1], transaction: operation)
                as? SecondBatch
        )
        try await operation.prepare(in: manager)
        try await operation.prepare(in: manager)
        XCTAssertEqual(first.prepares, 1)
        XCTAssertEqual(second.prepares, 1)
        XCTAssertEqual(manager.instances.count, 2)

        let provider = ObjectIdentifier(ServiceProbe.self)
        var graph = DependencyGraph()
        graph.record(manager.modules[0].id, dependencies: [provider])
        operation.cancelIfAffected(by: provider, policy: .safe, graph: graph)
        XCTAssertFalse(operation.isCancelled)
        operation.cancelIfAffected(by: provider, policy: .cascade, graph: graph)
        XCTAssertTrue(operation.isCancelled)
        operation.rollback(in: manager)
        XCTAssertTrue(manager.instances.isEmpty)
        XCTAssertTrue(manager.startupMetrics.isEmpty)
    }

    /// 第二批使用新的准备任务。卸载命中尚未创建的实例时，正在执行的业务也应看到取消。
    @MainActor
    func testUnloadCancelsCurrentPreparationTask() async throws {
        let manager = ModoraManager(types: [SecondBatch.self, FirstBatch.self])
        let operation = OperationTransaction(
            item: manager.modules[0],
            intent: .start,
            manager: manager
        )
        manager.currentOperation = operation
        defer {
            manager.currentOperation = nil
        }
        _ = try manager.buildInitializationPlan(for: manager.modules[0], transaction: operation)
        try await operation.prepare(in: manager)
        let item = manager.modules[1]
        let instance = try XCTUnwrap(
            manager.buildInitializationPlan(for: item, transaction: operation) as? FirstBatch
        )
        instance.onPrepare = { [weak operation] in
            operation?.cancelIfAffected(by: item.id, policy: .safe, graph: DependencyGraph())
            XCTAssertTrue(Task.isCancelled)
        }
        do {
            try await operation.prepare(in: manager)
            XCTFail("卸载后不应继续创建模块")
        } catch is CancellationError {}
        XCTAssertEqual(instance.prepares, 1)
        XCTAssertNil(manager.instances[item.id])
        operation.rollback(in: manager)
        XCTAssertTrue(manager.instances.isEmpty)
    }

    /// 先访问服务也不能调换补偿顺序。重复回滚和迟到的提交不得再次执行回调。
    @MainActor
    func testRollbackReleasesCandidateBeforeModulesAndServices() async throws {
        let manager = ModoraManager(types: [FirstBatch.self])
        let operation = OperationTransaction(
            item: manager.modules[0],
            intent: .start,
            manager: manager
        )
        manager.currentOperation = operation
        defer {
            manager.currentOperation = nil
        }
        let probe = ServiceProbe()
        operation.serviceParticipant = probe
        let instance = try XCTUnwrap(
            manager.buildInitializationPlan(for: manager.modules[0], transaction: operation)
                as? FirstBatch
        )
        instance.onDestroy = {
            probe.events.append("module")
        }
        try await operation.prepare(in: manager)
        let candidate = ResourceScope(owner: manager.modules[0])
        candidate.cleanup = CleanupActions()
        candidate.cleanup?.actions.append {
            probe.events.append("scope")
        }
        operation.candidatePage = candidate
        operation.rollback(in: manager)
        operation.rollback(in: manager)
        operation.commit(in: manager)
        XCTAssertNil(operation.candidatePage)
        XCTAssertEqual(probe.events, ["scope", "module", "rollback"])
    }

    @MainActor
    func testCommitFinalizesServicesOnceWithoutCreatingModulePlan() async {
        let manager = ModoraManager(types: [])
        let operation = OperationTransaction(
            root: ObjectIdentifier(Self.self),
            intent: .start,
            manager: manager
        )
        let probe = ServiceProbe()
        operation.serviceParticipant = probe
        operation.commit(in: manager)
        operation.commit(in: manager)
        operation.rollback(in: manager)
        XCTAssertNil(operation.moduleParticipant)
        XCTAssertEqual(probe.events, ["commit"])
    }
}

extension TransactionParticipantTests {
    /// 已完成事务不可反向切换，即使补偿或提交代码又同步触发取消。
    @MainActor
    func testOnlyOneTerminalTransition() throws {
        let manager = ModoraManager(types: [FirstBatch.self])
        for commit in [true, false] {
            let operation = OperationTransaction(
                root: ObjectIdentifier(Self.self),
                intent: .start,
                manager: manager
            )
            let probe = ServiceProbe()
            operation.serviceParticipant = probe
            var signals = 0
            operation.interrupt = {
                signals += 1
            }
            try operation.beginValidation()
            XCTAssertThrowsError(try operation.beginValidation())
            if commit {
                operation.commit(in: manager)
            }
            operation.cancel()
            operation.cancel()
            operation.commit(in: manager)
            operation.rollback(in: manager)
            operation.rollback(in: manager)
            operation.commit(in: manager)
            XCTAssertEqual(signals, commit ? 0 : 1)
            XCTAssertEqual(probe.events, commit ? ["commit"] : ["rollback"])
            XCTAssertEqual(operation.phase, commit ? .committed : .rolledBack)
            XCTAssertThrowsError(try operation.beginValidation())
        }
    }
}
