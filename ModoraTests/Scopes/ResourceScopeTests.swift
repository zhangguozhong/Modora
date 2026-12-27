import Foundation
@testable import ModoraCore
import XCTest

final class ResourceScopeTests: XCTestCase {
    @MainActor
    func testExternalScopesShareProviderUntilLastRelease() async {
        let store = ScopeStore()
        let first = ResourceScope(external: NSObject.self)
        let second = ResourceScope(external: NSObject.self)
        let provider = ObjectIdentifier(String.self)
        let firstID = UUID()
        let secondID = UUID()
        first.providers = [provider]
        store.insert(first, id: firstID)
        store.insert(second, id: secondID)
        store.add([provider], to: second)
        XCTAssertEqual(store.matching([provider]), [firstID, secondID])
        XCTAssertFalse(store.protects(first.owner.id))

        // 回调重入时，旧作用域已从索引摘除，同类型的另一份绑定仍受保护。
        let cleanup = CleanupActions()
        first.cleanup = cleanup
        var order: [Int] = []
        cleanup.actions.append {
            order.append(1)
        }
        cleanup.actions.append {
            XCTAssertFalse(store.contains(first))
            XCTAssertEqual(store.matching([provider]), [secondID])
            store.release([firstID])
            order.append(2)
        }
        cleanup.bindings.append {
            order.append(3)
        }
        store.release([firstID])
        store.release([firstID])
        XCTAssertEqual(order, [2, 1, 3])
        XCTAssertTrue(store.contains(second))
        store.release([secondID])
        XCTAssertFalse(store.protects(provider))
        XCTAssertTrue(store.isEmpty)
    }

    @MainActor
    func testRootAliasesDoNotKeepExternalBindingAlive() async {
        let scope = ResourceScope(external: NSObject.self)
        let service = NSObject()
        let serviceKey = ObjectIdentifier(Int.self)
        let aliases = [ObjectIdentifier(String.self), ObjectIdentifier(Double.self)]
        scope.values[serviceKey] = service
        do {
            let root = NSObject()
            for key in aliases {
                scope.values[key] = root
            }
            scope.transferRoot(root, deferred: true)
            XCTAssertTrue(scope.externalRoot === root)
            XCTAssertEqual(scope.rootKeys, Set(aliases))
        }
        XCTAssertNil(scope.externalRoot)
        XCTAssertEqual(scope.values.count, 1)
        XCTAssertTrue(scope.values[serviceKey] as? NSObject === service)
        scope.release()
        XCTAssertTrue(scope.values.isEmpty)
    }
}
