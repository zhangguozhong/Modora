import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import SwiftUI
import XCTest

private protocol RootAPI {}

private protocol BranchAPI {}

private struct GoRoot: ModuleRoute {}

private final class Root: SubApplication, RootAPI {
    static var provides: [Any.Type] {
        [RootAPI.self]
    }
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(GoRoot.self) { (_: Root, _, _) in
                Text("Root")
            }
        ]
    }
}

private final class Branch: SubApplication, BranchAPI {
    static var provides: [Any.Type] {
        [BranchAPI.self]
    }

    func inject(_ services: InjectionContext) throws {
        _ = try services.resolve(RootAPI.self)
    }
}

private final class Leaf: SubApplication {
    func inject(_ services: InjectionContext) throws {
        _ = try services.resolve(BranchAPI.self)
    }
}

private final class Sibling: SubApplication {
    func inject(_ services: InjectionContext) throws {
        _ = try services.resolve(RootAPI.self)
    }
}

private final class Pinned: SubApplication {
    static var retentionPolicy: ModuleRetentionPolicy {
        .permanent
    }
}

private final class Short: SubApplication {
    static var retentionPolicy: ModuleRetentionPolicy {
        .afterExit
    }
}

private final class Timed: SubApplication {
    static var retentionPolicy: ModuleRetentionPolicy {
        .idle(seconds: 0.04)
    }
}

private final class Counting: SubApplication, RootAPI {
    static var retentionPolicy: ModuleRetentionPolicy {
        .whenUnused
    }
    static var provides: [Any.Type] {
        [RootAPI.self]
    }
}

private final class Resource {}

private final class Owner: SubApplication {
    static var factories: [ServiceFactory] {
        [
            .init(Resource.self, scope: .application) {
                Resource()
            }
        ]
    }
}

private final class Client: SubApplication {
    var resource: Resource?
    func inject(_ services: InjectionContext) throws {
        resource = try services.resolve(Resource.self)
    }
}

final class Reclamation: XCTestCase {
    @MainActor
    func testSafeCascadeAndReenable() async {
        let c = ModoraManager(types: [Root.self, Branch.self, Leaf.self])
        let e = c.modules
        c.open(e[2])
        await c.waitUntilIdle()
        weak var leaf: (any ApplicationModule)?
        leaf = c.instances[e[2].id]
        c.unload(e[0])
        await c.waitUntilIdle()
        XCTAssertTrue(c.disabledModuleIDs.isEmpty)
        XCTAssertEqual(c.instances.count, 3)
        c.unload(e[0], policy: .cascade)
        c.open(GoRoot())
        c.open(e[2])
        await c.waitUntilIdle()
        XCTAssertNil(leaf)
        XCTAssertEqual(c.disabledModuleIDs.count, 3)
        XCTAssertTrue(c.instances.isEmpty)
        XCTAssertNil(c.currentPage)
        XCTAssertFalse(c.canGoBack)
        c.enable(e[0])
        c.open(GoRoot())
        await c.waitUntilIdle()
        XCTAssertEqual(c.activeModuleID, e[0].id)
    }

    @MainActor
    func testReleaseUnusedPreservesSharedDependency() async {
        let c = ModoraManager(types: [Root.self, Branch.self, Leaf.self, Sibling.self])
        let e = c.modules
        c.open(e[2])
        c.open(e[3])
        c.unload(e[2], policy: .releaseUnused)
        await c.waitUntilIdle()
        XCTAssertNil(c.instances[e[1].id])
        XCTAssertEqual(c.instances.count, 2)
        XCTAssertEqual(c.activeModuleID, e[3].id)
        XCTAssertEqual(c.disabledModuleIDs, [e[2].id])
        c.unload(e[3], policy: .releaseUnused)
        await c.waitUntilIdle()
        XCTAssertTrue(c.instances.isEmpty)
    }

    @MainActor
    func testPressureProtectsActiveGraphAndPermanent() async {
        let c = ModoraManager(types: [Root.self, Branch.self, Leaf.self, Pinned.self, Sibling.self])
        let e = c.modules
        for index in [3, 4, 2] {
            c.open(e[index])
        }
        c.handleMemoryPressure()
        await c.waitUntilIdle()
        XCTAssertEqual(c.instances.count, 4)
        XCTAssertNil(c.instances[e[4].id])
        c.open(e[3])
        c.handleMemoryPressure()
        await c.waitUntilIdle()
        XCTAssertEqual(c.instances.count, 1)
        c.open(e[2])
        await c.waitUntilIdle()
        XCTAssertEqual(c.instances.count, 4)
    }

    @MainActor
    func testTimerCancelsOnReuseAndReclaims() async throws {
        let c = ModoraManager(types: [Timed.self, Pinned.self])
        let e = c.modules
        for index in [0, 1, 0] {
            c.open(e[index])
        }
        await c.waitUntilIdle()
        weak var instance: (any ApplicationModule)?
        instance = c.instances[e[0].id]
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNotNil(instance)
        c.open(e[1])
        await c.waitUntilIdle()
        for _ in 0..<100 where instance != nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(instance)
        XCTAssertTrue(c.disabledModuleIDs.isEmpty)
    }

    @MainActor
    func testExitAndLastConsumer() async {
        let c = ModoraManager(types: [Counting.self, Sibling.self, Short.self, Pinned.self])
        let e = c.modules
        c.open(e[1])
        c.open(e[2])
        c.open(e[3])
        await c.waitUntilIdle()
        XCTAssertNil(c.instances[e[2].id])
        XCTAssertNotNil(c.instances[e[0].id])
        c.destroyInstance(e[1])
        await c.waitUntilIdle()
        XCTAssertNil(c.instances[e[0].id])
    }

    @MainActor
    func testFactoryOwnershipAndEviction() async {
        let c = ModoraManager(types: [Owner.self, Client.self])
        let e = c.modules
        c.open(e[1])
        await c.waitUntilIdle()
        weak var token: Resource?
        token = (c.instances[e[1].id] as? Client)?.resource
        XCTAssertNotNil(token)
        c.unload(e[0])
        await c.waitUntilIdle()
        XCTAssertTrue(c.disabledModuleIDs.isEmpty)
        c.unload(e[0], policy: .cascade)
        await c.waitUntilIdle()
        XCTAssertNil(token)
        c.enable(e[1])
        c.open(e[1])
        await c.waitUntilIdle()
        XCTAssertTrue(c.instances.isEmpty)
    }
}

private final class SlowLoad: SubApplication {
    func prepare() async throws {
        try await Task.sleep(nanoseconds: 1_000_000_000)
    }
}

extension Reclamation {
    @MainActor
    func testUnloadDuringPreparation() async {
        let c = ModoraManager(types: [SlowLoad.self])
        let item = c.modules[0]
        c.open(item)
        for _ in 0..<100 where c.moduleStates[item.id] != .initializing {
            await Task.yield()
        }
        XCTAssertEqual(c.moduleStates[item.id], .initializing)
        c.unload(item)
        await c.waitUntilIdle()
        XCTAssertEqual(c.moduleStates[item.id], .disabled)
        XCTAssertTrue(c.instances.isEmpty)
        XCTAssertNil(c.currentPage)
        XCTAssertFalse(
            c.logs.contains {
                $0.hasSuffix("创建")
            }
        )
    }

    @MainActor
    func testIdleTaskDoesNotRetainContainer() async {
        weak var modora: ModoraManager?
        do {
            let c = ModoraManager(types: [Timed.self, Independent.self])
            modora = c
            c.open(c.modules[0])
            c.open(c.modules[1])
            await c.waitUntilIdle()
        }
        XCTAssertNil(modora)
    }
}

private final class Managed: SubApplication {
    static var cleanups = 0
    static var fail = false
    var job: Task<Void, Never>?
    func inject(_ services: InjectionContext) throws {
        let task = Task<Void, Never> {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
        }
        job = task
        try services.track(task)
        try services.onRelease {
            Managed.cleanups += 1
        }
        if Self.fail {
            throw CancellationError()
        }
    }
}

extension Reclamation {
    @MainActor
    func testCleanupOnRollbackPressureAndUnload() async {
        Managed.cleanups = 0
        Managed.fail = true
        let c = ModoraManager(types: [Managed.self, Pinned.self])
        let e = c.modules
        c.open(e[0])
        await c.waitUntilIdle()
        XCTAssertEqual(Managed.cleanups, 1)
        Managed.fail = false
        c.open(e[0])
        await c.waitUntilIdle()
        let task = (c.instances[e[0].id] as? Managed)?.job
        c.open(e[1])
        c.handleMemoryPressure()
        await c.waitUntilIdle()
        XCTAssertEqual(task?.isCancelled, true)
        XCTAssertEqual(Managed.cleanups, 2)
        c.open(e[0])
        c.unload(e[0])
        c.unload(e[0])
        await c.waitUntilIdle()
        XCTAssertEqual(Managed.cleanups, 3)
    }
}

extension Reclamation {
    @MainActor
    func testRepeatedUnloadEnableAndPressure() async {
        let c = ModoraManager(types: [Root.self, Branch.self, Leaf.self, Pinned.self])
        let e = c.modules
        for _ in 0..<100 {
            c.open(e[2])
            await c.waitUntilIdle()
            weak var leaf: (any ApplicationModule)?
            leaf = c.instances[e[2].id]
            weak var provider: (any ApplicationModule)?
            provider = c.instances[e[0].id]
            XCTAssertNotNil(provider)
            XCTAssertNotNil(leaf)
            c.open(e[3])
            c.handleMemoryPressure()
            await c.waitUntilIdle()
            XCTAssertNil(leaf)
            XCTAssertNil(provider)
            c.open(e[2])
            await c.waitUntilIdle()
            weak var fresh: (any ApplicationModule)?
            fresh = c.instances[e[2].id]
            XCTAssertNotNil(fresh)
            c.unload(e[0], policy: .cascade)
            await c.waitUntilIdle()
            XCTAssertNil(fresh)
            XCTAssertEqual(c.instances.count, 1)
            for item in e {
                c.enable(item)
            }
            await c.waitUntilIdle()
            XCTAssertTrue(c.disabledModuleIDs.isEmpty)
        }
    }
}
