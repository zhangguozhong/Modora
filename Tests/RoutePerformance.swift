import Foundation
#if MODORA_LEGACY_CORE
import ModoraCore
#else
import ModoraModule
import ModoraRouter
import ModoraService
#endif

// 同一可执行入口比较旧式手动注入、宏注入和独立路由。关闭日志和历史，避免字符串及截断干扰。
@MainActor
private protocol Reading: AnyObject {
    func read(_ i: Int) -> Int
}

@BizModule
private final class Source: BizModule, Reading {
    static var provides: [Any.Type] {
        [Reading.self]
    }

    @inline(never)
    func read(_ i: Int) -> Int {
        i &* 3
    }
}

#if STATIC || RESOLUTION
private struct Visit: TypedRoute {
    typealias Output = Page
}
#else
private struct Visit: ModuleRoute {}
#endif

#if INDEPENDENT || STATIC || RESOLUTION
#if STATIC || RESOLUTION
#if RESOLUTION
private struct Run: ActionRoute {}
#endif
@RouteProvider
private enum Routes {
    #if RESOLUTION
    @Route
    static func run(_ request: Run) {}
    #endif

    @Route
    static func detail(_ request: Visit) -> Page {
        Page()
    }
}
#else
@RouteProvider
private struct Routes {
    @Route
    func detail(_ request: Visit) -> Page {
        Page()
    }
}

#endif
@MainActor
private final class Page {
    @Injected
    var reader: any Reading
}
#else
#if AUTOMATIC
@SubApp
private final class Screen: SubApplication {
    @Injected
    var reader: any Reading
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Visit.self) { (screen: Screen, _, _) in
                Page(screen: screen)
            }
        ]
    }
}
#else
@SubApp
private final class Screen: SubApplication {
    var reader: (any Reading)!
    func inject(_ context: InjectionContext) throws {
        reader = try context.resolve(Reading.self)
    }
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Visit.self) { (screen: Screen, _, _) in
                Page(screen: screen)
            }
        ]
    }
}
#endif
private final class Page {
    let screen: Screen
    @MainActor
    var reader: any Reading {
        screen.reader
    }

    init(screen: Screen) {
        self.screen = screen
    }
}
#endif

@main
struct Performance {
    // 禁止把整个循环合并到一次属性读取。每次均跨函数边界访问同一个实例。
    @MainActor
    @inline(never)
    private static func sample(_ page: Page, _ i: Int) -> Int {
        page.reader.read(i)
    }

    @MainActor
    static func main() async {
        var config = ModoraConfiguration()
        config.diagnostics.isEnabled = false
        config.navigation.maximumHistoryCount = 0

        func now() -> UInt64 {
            DispatchTime.now().uptimeNanoseconds
        }
        let start = now()
        let manager = ModoraManager(configuration: config)
        let created = now()
        manager.open(Visit())
        await manager.waitUntilIdle()
        #if RESOLUTION
        // 复用已经激活的提供者，单独测量新接口，避免与旧版页面展示混在一起。
        let loops = 1000
        let checkpoint = now()
        for _ in 0..<loops {
            let result = try! await manager.resolve(Visit())
            precondition(result.reader.read(2) == 6)
        }
        await Task.yield()
        await manager.waitUntilIdle()
        let resolved = now()
        for _ in 0..<loops {
            try! await manager.perform(Run())
        }
        let performed = now()
        for _ in 0..<loops {
            precondition(manager.canOpen(Visit()))
        }
        let checked = now()
        print(
            Double(resolved - checkpoint) / Double(loops),
            Double(performed - resolved) / Double(loops),
            Double(checked - performed) / Double(loops)
        )
        #else
        let first = now()
        let visits = 1000
        for _ in 0..<visits {
            manager.open(Visit())
            await manager.waitUntilIdle()
        }
        let end = now()
        guard let page = manager.currentPage as? Page, manager.lastError == nil else {
            fatalError("未成功构建页面")
        }
        var sum = 0
        let reads = 1_000_000
        let begin = now()
        for i in 0..<reads {
            sum &+= sample(page, i)
        }
        let done = now()
        precondition(sum == 3 * reads * (reads - 1) / 2)
        // 纳秒。前两项为单次耗时，后两项为每次操作的均值。
        print(
            created - start,
            first - created,
            Double(end - first) / Double(visits),
            Double(done - begin) / Double(reads)
        )
        #endif
    }
}
