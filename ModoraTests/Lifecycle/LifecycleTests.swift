import SwiftUI
import XCTest
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService

private final class Flaky: SubApplication {
    static var attempts = 0
    func prepare() async throws {
        Self.attempts += 1
        await Task.yield()
        if Self.attempts == 1 {
            throw CancellationError()
        }
    }
}

private final class Token {}

private final class Local {}

private final class Ephemeral {}

private final class Shared {}

private final class Scoped: SubApplication {
    static var factories: [ServiceFactory] {
        [
            .init(Token.self, scope: .session) {
                Token()
            },
            .init(Local.self, scope: .module) {
                Local()
            },
            .init(Ephemeral.self, scope: .transient) {
                Ephemeral()
            },
            .init(Shared.self, scope: .application) {
                Shared()
            }
        ]
    }
    var token: Token?
    var shared: Shared?
    func inject(_ services: InjectionContext) throws {
        token = try services.resolve(Token.self)
        shared = try services.resolve(Shared.self)
        let a = try services.resolve(Local.self)
        let b = try services.resolve(Local.self)
        let x = try services.resolve(Ephemeral.self)
        let y = try services.resolve(Ephemeral.self)
        XCTAssertTrue(a === b)
        XCTAssertFalse(x === y)
    }
}

private final class Dup1: SubApplication {
    static var provides: [Any.Type] {
        [Token.self]
    }
}

private final class Dup2: SubApplication {
    static var provides: [Any.Type] {
        [Token.self]
    }
}

private final class Slow: SubApplication {
    func prepare() async throws {
        try await Task.sleep(nanoseconds: 1_000_000_000)
    }
}

final class Lifecycle: XCTestCase {
    @MainActor
    func testRetryAndCoalescing() async {
        Flaky.attempts = 0
        let modora = ModoraManager(types: [Flaky.self])
        let entry = modora.modules[0]
        modora.open(entry)
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.moduleStates[entry.id], .failed)
        XCTAssertTrue(modora.instances.isEmpty)
        for _ in 0..<20 {
            modora.open(entry)
        }
        await modora.waitUntilIdle()
        XCTAssertEqual(Flaky.attempts, 2)
        XCTAssertEqual(modora.moduleStates[entry.id], .active)
    }

    @MainActor
    func testScopes() async throws {
        let modora = ModoraManager(types: [Scoped.self])
        let item = modora.modules[0]
        modora.open(item)
        await modora.waitUntilIdle()
        let one = try XCTUnwrap(modora.instances[item.id] as? Scoped)
        modora.destroyInstance(item)
        modora.open(item)
        await modora.waitUntilIdle()
        let two = try XCTUnwrap(modora.instances[item.id] as? Scoped)
        XCTAssertTrue(one.token === two.token)
        modora.resetSession()
        modora.open(item)
        await modora.waitUntilIdle()
        let three = try XCTUnwrap(modora.instances[item.id] as? Scoped)
        XCTAssertFalse(one.token === three.token)
        XCTAssertTrue(one.shared === three.shared)
    }

    @MainActor
    func testFaultIsolationAndCancellation() async {
        let modora = ModoraManager(types: [Independent.self, Dup1.self, Dup2.self, Slow.self])
        XCTAssertFalse(modora.configurationIssues.isEmpty)
        modora.open(modora.modules[0])
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.activeModuleID, modora.modules[0].id)
        modora.open(modora.modules[3])
        while modora.moduleStates[modora.modules[3].id] != .initializing {
            await Task.yield()
        }
        modora.resetSession()
        await modora.waitUntilIdle()
        XCTAssertTrue(modora.instances.isEmpty)
        XCTAssertNil(modora.currentPage)
    }
}
