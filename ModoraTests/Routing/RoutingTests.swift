import SwiftUI
import XCTest
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService

private struct Jump: ModuleRoute {}

private final class Receiver: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Jump.self) { (_: Receiver, _, _) in
                Text("ModuleDestination")
            }
        ]
    }
}

private final class Origin: SubApplication {
    var retained: ModuleRouter?
    func home(_ router: ModuleRouter) -> AnyView {
        retained = router
        return AnyView(Text("Origin"))
    }
}

private final class Loop: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Jump.self) { (module: Loop, _, router) in
                module.home(router)
            }
        ]
    }

    func home(_ router: ModuleRouter) -> AnyView {
        router.open(Jump())
        return AnyView(Text("Loop"))
    }
}

final class Routing: XCTestCase {
    @MainActor
    func testStaleRouterAndGate() async throws {
        let modora = ModoraManager(types: [Origin.self, Receiver.self])
        let entry = modora.modules[0]
        modora.open(entry)
        await modora.waitUntilIdle()
        let router = try XCTUnwrap((modora.instances[entry.id] as? Origin)?.retained)
        modora.shouldOpenRoute = { _ in
            false
        }
        router.open(Jump())
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.activeModuleID, entry.id)
        XCTAssertNotNil(modora.lastError)
        modora.shouldOpenRoute = nil
        modora.destroyInstance(entry)
        await modora.waitUntilIdle()
        router.open(Jump())
        await modora.waitUntilIdle()
        XCTAssertNil(modora.activeModuleID)
    }

    @MainActor
    func testLoopBound() async {
        let modora = ModoraManager(
            types: [Loop.self],
            configuration: .init(navigation: .init(maximumNavigationHops: 4))
        )
        modora.open(Jump())
        await modora.waitUntilIdle()
        XCTAssertNotNil(modora.lastError)
        XCTAssertEqual(modora.instances.count, 1)
    }

    @MainActor
    func testStressAndRelease() async {
        let modora = ModoraManager(types: [Origin.self, Receiver.self])
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<200 {
            modora.open(modora.modules[0])
            modora.open(Jump())
            await modora.waitUntilIdle()
            weak var first: (any ApplicationModule)?
            first = modora.instances[modora.modules[0].id]
            weak var second: (any ApplicationModule)?
            second = modora.instances[modora.modules[1].id]
            XCTAssertNotNil(first)
            XCTAssertNotNil(second)
            modora.destroyAllInstances()
            await modora.waitUntilIdle()
            XCTAssertNil(first)
            XCTAssertNil(second)
        }
        print("200 cycles (ms):", (ProcessInfo.processInfo.systemUptime - start) * 1000)
        print("registry scan (ms):", ModoraTypeRegistry.snapshot.elapsed * 1000)
    }
}

extension Routing {
    @MainActor
    func testBackAndSessionBoundary() async {
        let modora = ModoraManager(types: [Origin.self, Receiver.self])
        modora.open(modora.modules[0])
        modora.open(Jump())
        await modora.waitUntilIdle()
        XCTAssertTrue(modora.canGoBack)
        modora.goBack()
        await modora.waitUntilIdle()
        XCTAssertEqual(modora.activeModuleID, modora.modules[0].id)
        XCTAssertFalse(modora.canGoBack)
        modora.open(Jump())
        await modora.waitUntilIdle()
        modora.resetSession()
        modora.goBack()
        await modora.waitUntilIdle()
        XCTAssertNil(modora.activeModuleID)
        XCTAssertFalse(modora.canGoBack)
    }
}
