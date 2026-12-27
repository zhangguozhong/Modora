import XCTest
@testable import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
@testable import ModoraUIKit

private final class A: BizModule {}

private final class B: BizModule {}

private final class C: BizModule {}

private final class D: BizModule {}

final class InfrastructureTests: XCTestCase {
    @MainActor
    func testFactoryCycleWithExternalConsumerAndProvider() {
        let items = ModoraManager(types: [A.self, B.self, C.self, D.self]).modules
        let ids = items.map(\.id)
        var graph = DependencyGraph()
        graph.record(ids[0], dependencies: [ids[1]])
        graph.record(ids[1], dependencies: [ids[2]])
        graph.record(ids[2], dependencies: [ids[1], ids[3]])
        graph.record(ids[3], dependencies: [])
        XCTAssertEqual(graph.releaseOrder(items).map(\.id), [ids[0], ids[2], ids[1], ids[3]])
        XCTAssertEqual(graph.transitiveConsumers(of: [ids[3]]), Set(ids))
    }

    @MainActor
    func testWeakStoreIdentityReentryAndRelease() {
        let store = WeakManagerStore()
        let first = ModoraManager(types: [])
        store.add(first)
        store.add(first)
        var next: ModoraManager? = ModoraManager(types: [])
        weak var target: ModoraManager?
        target = next
        let snapshot = store.allObjects
        for _ in snapshot {
            if let next {
                store.add(next)
            }
        }
        XCTAssertEqual(snapshot.count, 1)
        XCTAssertEqual(store.allObjects.count, 2)
        next = nil
        XCTAssertNil(target)
        for _ in 0..<500 {
            store.add(ModoraManager(types: []))
        }
        XCTAssertEqual(store.allObjects.count, 1)
    }

    @MainActor
    func testBackgroundBatchIgnoresLateFailureAndDuplicateDrain() {
        let sessions = BackgroundSessionCoordinator()
        var result: [Int] = []
        var reject: ((Bool) -> Void)?
        let first = sessions.begin(
            "transfer",
            completion: {
                result.append(1)
            }
        ) {
            reject = $0
        }
        let duplicate = sessions.begin(
            "transfer",
            completion: {
                result.append(2)
            }
        ) { _ in
            XCTFail()
        }
        XCTAssertEqual(first, duplicate)
        sessions.finish("transfer", batch: first)
        let second = sessions.begin(
            "transfer",
            completion: {
                result.append(3)
            }
        ) {
            $0(true)
        }
        reject?(false)
        sessions.finish("transfer", batch: first)
        XCTAssertEqual(result, [1, 2])
        sessions.finish("transfer", batch: second)
        sessions.finish("transfer", batch: second)
        XCTAssertEqual(result, [1, 2, 3])
    }

    func testQueueFilteringAndReuse() {
        var queue = FIFOQueue<Int>()
        for i in 0..<1000 {
            queue.append(i)
        }
        for i in 0..<333 {
            XCTAssertEqual(queue.popFirst(), i)
        }
        queue.removeAll {
            $0.isMultiple(of: 2)
        }
        for i in stride(from: 333, to: 1000, by: 2) {
            XCTAssertEqual(queue.popFirst(), i)
        }
        XCTAssertNil(queue.popFirst())
        queue.append(7)
        XCTAssertEqual(queue.popFirst(), 7)
    }
}
