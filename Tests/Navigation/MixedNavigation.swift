import SwiftUI
import ModoraModule
import ModoraRouter
import ModoraPresentation
struct Pay: CallbackRoute, NavigationPolicyProviding {
    typealias Callbacks = (Int) -> Void
    var navigationPolicy: NavigationPolicy = .standard
}
@RouteProvider
enum Payments {
    @Route
    static func payment(_ r: Pay, context: RouteContext) throws -> UIViewController {
        Ledger.made += 1
        try context.onRelease { Ledger.released += 1 }
        return UIViewController()
    }
}
/// 受管页、原生页交替入栈，原生页只负责提供栈身份，不获得下层回调权限。
@MainActor
func mixed(_ w: UIWindow) async throws {
    let m = ModoraManager(types: [Pages.self, Payments.self])
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    let root = UIViewController(), n = Nav(rootViewController: root)
    w.rootViewController = n
    await settle(160)
    try check(m.attach(n), "attach")
    m.navigationAttachment?.animate = false
    let id = try await m.openAndWait(Visit())
    let a = n.topViewController!, x = UIViewController()
    let router = m.currentRouter!
    n.pushViewController(x, animated: false)
    await settle(80)
    try check(router.task({}) == nil, "covered router denied")
    var hits = 0
    _ = try await m.open(Pay(), callbacks: { hits += $0 }).value()
    try check(
        n.viewControllers.count == 4 && n.viewControllers[1] === a && n.viewControllers[2] === x
            && m.retainedPresentations.first?.token == id,
        "A X B"
    )
    try check(m.currentRouter?.emit(Pay.self, value: 1) == true && hits == 1, "callback")
    let b = n.topViewController!, br = m.currentRouter!, y = UIViewController()
    n.pushViewController(y, animated: false)
    await settle(55)
    try check(!br.emit(Pay.self, value: 1), "covered B cannot emit")
    let result = Task { try await m.openForResult(Answer()) }
    await settle(120)
    await m.waitUntilIdle()
    try check(
        n.viewControllers.count == 6 && n.viewControllers[4] === y && Ledger.live == 3,
        "A X B Y C"
    )
    try check(m.currentRouter?.finish(Answer.self, returning: 42) == true, "finish C")
    let value = try await result.value
    try check(value == 42, "result once")
    m.goBack()
    await m.waitUntilIdle()
    await settle(130)
    try check(
        n.topViewController === y && m.currentPage as? UIViewController === b
            && !br.emit(Pay.self, value: 1) && Ledger.live == 2,
        "C back to Y leaves B covered"
    )
    n.popViewController(animated: false)
    await settle(120)
    try check(br.emit(Pay.self, value: 1) && hits == 2, "Y back to B resumes callback")
    try check(m.navigation.shouldPop(in: n), "gate B to X")
    n.popViewController(animated: false)
    m.navigation.didChangeStack(in: n)
    await settle(240)
    await m.waitUntilIdle()
    try check(
        n.viewControllers == [root, a, x] && m.presentationID == id && router.task({}) == nil
            && Ledger.live == 1 && m.standalonePresentation?.id == m.activeModuleID,
        "B back to X and restore provider A"
    )
    let snapshot = n.viewControllers
    n.mode = 1
    do {
        _ = try await m.openAndWait(Pay())
        throw Issue(name: "swallowed push accepted")
    } catch is Issue { throw Issue(name: "unexpected success") } catch {}
    await settle(100)
    try check(
        snapshot == n.viewControllers && Ledger.live == 1 && m.presentationID == id,
        "swallowed native push rolls back"
    )
    n.mode = 2
    _ = try? await m.openAndWait(Pay())
    await settle(160)
    try check(
        n.viewControllers == snapshot + [n.foreign] && Ledger.live == 1 && m.presentationID == id,
        "foreign append survives failed push"
    )
    n.popViewController(animated: false)
    n.mode = 0
    let before = m.presentationID
    let request = m.submit(Pay())
    n.popViewController(animated: false)
    let success = try? await request.value()
    try check(
        success == nil && before == m.presentationID && n.topViewController === a,
        "stale native origin denied"
    )
    try check(router.task({}) != nil, "A can run again")
    n.pushViewController(x, animated: false)
    await settle(120)
    _ = try await m.openAndWait(Pay())
    let group = m.standalonePresentation!
    m.unload(group, policy: .cascade)
    await m.waitUntilIdle()
    await settle(150)
    try check(!m.canOpen(Pay()) && n.viewControllers.contains(x), "cascade preserves foreign page")
    await m.detach()
    await m.waitUntilIdle()
    await settle(120)
    try check(Ledger.live == 0 && !br.emit(Pay.self, value: 1), "release all and stale callback")
}
@MainActor
final class Nav: UINavigationController {
    var mode = 0
    let foreign = UIViewController()
    override func pushViewController(_ page: UIViewController, animated: Bool) {
        if mode == 1 { return }
        super.pushViewController(page, animated: animated)
        if mode == 2 { super.pushViewController(foreign, animated: false) }
    }
}
/// 通过实际挂窗确认 SwiftUI 的类型化路径与绑定版本同步。
@MainActor
func mixedPath(_ w: UIWindow) async throws {
    let session = NavigationSession()
    let m = await make(session)
    let original = Store()
    var refuse = false, attempts = 0
    let adapter = PathModel(
        session,
        read: { original.items },
        write: {
            attempts += 1
            if !refuse { original.items = $0 }
        },
        embed: Screen.visit,
        extract: {
            if case .visit(let token) = $0 { return token }
            return nil
        }
    )
    try check(adapter.attach(m), "typed attach")
    w.rootViewController = UIHostingController(rootView: Host(bridge: adapter, m: m))
    await settle(320)
    let a = try await m.openAndWait(Leaf(page: AnyView(Text("first"))))
    await settle()
    let staleChild = try await inheritedTask(m)
    let old = adapter.binding
    adapter.binding.wrappedValue.append(.other)
    await settle()
    let expected: [Screen] = [.host, .visit(a), .other]
    try check(adapter.path == expected && m.currentRouter?.task({}) == nil, "SwiftUI native suffix")
    // 在调度器已经接纳来源、适配器尚未预写时撤掉原生页面。
    let write = session.prepareHost!
    var intercepted = false
    session.prepareHost = { page in
        intercepted = true
        adapter.binding.wrappedValue.removeLast()
        return try await write(page)
    }
    let stale = try? await m.openAndWait(Leaf(page: AnyView(Text("stale"))))
    session.prepareHost = write
    try await staleChild()
    try check(
        intercepted && stale == nil && adapter.path == [.host, .visit(a)] && Ledger.live == 1,
        "SwiftUI origin lost before write"
    )
    await settle()
    adapter.binding.wrappedValue.append(.other)
    await settle()
    let initialWrites = attempts
    refuse = true
    let bad = try? await m.openAndWait(Leaf(page: AnyView(Text("bad"))))
    refuse = false
    try check(
        bad == nil && attempts > initialWrites && adapter.path == expected && Ledger.live == 1,
        "SwiftUI refused rollback"
    )
    let label = ScreenStore()
    let b = try await m.openAndWait(Leaf(page: AnyView(PrivateLeaf(store: label))))
    await settle()
    old.wrappedValue = []
    try check(
        adapter.path == expected + [.visit(b)] && label.label?.window === w,
        "SwiftUI real mount + stale binding"
    )
    adapter.binding.wrappedValue.removeLast()
    await settle()
    await m.waitUntilIdle()
    try check(
        adapter.path == expected && m.presentationID == a && Ledger.live == 1
            && m.currentRouter?.task({}) == nil,
        "SwiftUI B to X"
    )
    adapter.binding.wrappedValue.removeLast()
    await settle()
    try check(m.currentRouter?.task({}) != nil, "SwiftUI X to A")
    adapter.close()
    await m.waitUntilIdle()
    try check(Ledger.live == 0, "SwiftUI close")
}
extension Leaf: NavigationPolicyProviding {
    var navigationPolicy: NavigationPolicy { .standard }
}
/// 隐藏栈的事件不能改变前台访问，旧任务也不能在页面重新出现后恢复权限。
@MainActor
func mixedTabs(_ w: UIWindow) async throws {
    let tabs = UITabBarController(),
        left = UINavigationController(rootViewController: UIViewController()),
        right = UINavigationController(rootViewController: UIViewController())
    tabs.viewControllers = [left, right]
    w.rootViewController = tabs
    await settle(230)
    let m = ModoraManager(types: [Pages.self, Payments.self])
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    try check(m.attach(left), "left stack")
    m.navigationAttachment?.animate = false
    let first = try await m.openAndWait(Visit())
    let source = m.currentRouter!
    let staleChild = try await inheritedTask(m)
    let child = UIViewController()
    var resume: CheckedContinuation<Void, Never>?
    let late = source.task {
        await withCheckedContinuation { resume = $0 }
        m.open(Pay())
    }
    // 等待受管任务确实进入挂起点，避免模拟器负载改变任务启动顺序。
    for _ in 0..<200 where resume == nil { await settle(10) }
    try check(resume != nil, "page task started")
    left.pushViewController(child, animated: false)
    m.navigation.didChangeStack(in: left)
    await settle(150)
    left.popViewController(animated: false)
    await settle(120)
    try await staleChild()
    resume?.resume()
    await late?.value
    await m.waitUntilIdle()
    try check(
        late?.isCancelled == true && m.presentationID == first,
        "task cannot cross observed cover"
    )
    left.pushViewController(child, animated: false)
    await settle(100)
    _ = try await m.openAndWait(Pay())
    tabs.selectedIndex = 1
    await settle(250)
    try check(m.attach(right), "right stack")
    m.navigationAttachment?.animate = false
    let second = try await m.openAndWait(Pay())
    left.popViewController(animated: false)
    m.navigation.didChangeStack(in: left)
    await settle(200)
    try check(m.presentationID == second && Ledger.live == 2, "hidden pop only releases left B")
    tabs.selectedIndex = 0
    await settle(240)
    try check(
        m.attach(left) && m.presentationID == first
            && m.standalonePresentation?.id == m.activeModuleID && left.topViewController === child
            && source.task({}) == nil,
        "hidden provider restored under native page"
    )
    left.popViewController(animated: false)
    await settle(150)
    try check(source.task({}) != nil, "resume original tab")
    m.disconnect()
    await m.waitUntilIdle()
    try check(Ledger.live == 0, "disconnect releases both stacks")
}

extension Pay: CoalescingRoute { nonisolated var coalescingKey: AnyHashable { 1 } }
extension Answer: NavigationPolicyProviding { var navigationPolicy: NavigationPolicy { .standard } }

/// 分别覆盖交互取消及历史卸载、未交付结果取消、同键请求和显式返回竞争。
@MainActor
func edgeCases(_ w: UIWindow) async throws {
    for scenario in 0..<3 {
        let m = ModoraManager(types: [Pages.self, Payments.self])
        m.connect(SceneContext())
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        let root = UIViewController(), n = UINavigationController(rootViewController: root)
        w.rootViewController = n
        await settle(200)
        try check(m.attach(n), "edge attach")
        m.navigationAttachment?.animate = false
        var cancelled = false
        if scenario == 1 {
            Task { @MainActor in
                do { _ = try await m.openForResult(Answer()) } catch is CancellationError {
                    cancelled = true
                } catch { log("unexpected result error \(error)") }
            }
            await settle(190)
        } else {
            _ = try await m.openAndWait(Visit())
        }
        let a = m.standalonePresentation!, token = m.presentationID!
        let child = UIViewController()
        let task = m.currentRouter!.task {
            n.pushViewController(child, animated: false)
            m.open(Pay())
        }
        await task?.value
        await m.waitUntilIdle()
        await settle(150)
        try check(
            n.topViewController === child && Ledger.live == 1,
            "same turn task cannot borrow native authority"
        )
        if scenario == 2 {
            let stale = m.submit(Pay())
            n.popViewController(animated: false)
            let fresh = m.submit(Pay())
            let denied = try? await stale.value()
            let accepted = try? await fresh.value()
            try check(
                denied == nil && accepted != nil && n.viewControllers.count == 3,
                "independent coalescing origins"
            )
        } else {
            _ = try await m.openAndWait(Pay())
        }
        let b = m.standalonePresentation!, page = n.topViewController!
        try check(
            m.moduleStates[a.id] == .inactive && m.moduleStates[b.id] == .active,
            "standalone states"
        )
        if scenario == 0 {
            let gesture = Gesture()
            n.delegate = gesture
            n.popViewController(animated: true)
            gesture.driver.update(0.55)
            await settle(120)
            gesture.driver.cancel()
            await settle(650)
            n.delegate = nil
            try check(
                n.topViewController === page && m.activeModuleID == b.id && Ledger.live == 2,
                "mixed interactive cancellation"
            )
            m.unload(a, policy: .cascade)
            await m.waitUntilIdle()
            await settle(250)
            try check(
                n.viewControllers == [root, child, page] && !m.canOpen(Visit()) && Ledger.live == 1,
                "remove retired A only"
            )
        } else if scenario == 1 {
            m.destroyInstance(b)
            await m.waitUntilIdle()
            await settle(200)
            try check(
                cancelled && Ledger.live == 0 && n.viewControllers == [root, child],
                "destroy cancels retained result"
            )
        } else {
            m.popTo(token)
            let y = UIViewController()
            n.pushViewController(y, animated: false)
            await m.waitUntilIdle()
            await settle(160)
            try check(
                n.topViewController === y && m.activeModuleID == b.id && Ledger.live == 2,
                "popTo cannot remove new native top"
            )
        }
        m.disconnect()
        await m.waitUntilIdle()
        try check(Ledger.live == 0, "edge release")
    }
}
@MainActor
enum Audit {
    static var trace = [String]()
    static var measuring = false
    static var reject = false
    static var onBankEntry: (@MainActor () -> Void)?
    static func record(_ s: String) {
        guard !measuring else { return }
        trace.append(s)
        log("event " + s)
    }
}
final class Shop: SubApplication {
    func subAppWillEnter() { Audit.record("A+") }
    func subAppDidEnter() { Audit.record("A!") }
    func subAppWillExit() { Audit.record("A-") }
    func subAppDidExit() { Audit.record("A.") }
    func home(_ router: ModuleRouter) -> UIViewController { UIViewController() }
}
final class Bank: SubApplication, SubApplicationEntryValidating {
    func validateEntry() async throws { if Audit.reject { throw CancellationError() } }
    func subAppWillEnter() {
        Audit.record("B+")
        Audit.onBankEntry?()
    }
    func subAppDidEnter() { Audit.record("B!") }
    func subAppWillExit() { Audit.record("B-") }
    func subAppDidExit() { Audit.record("B.") }
    func home(_ router: ModuleRouter) -> UIViewController { UIViewController() }
}
struct Order: ResultRoute, NavigationPolicyProviding {
    typealias Result = Int
    var navigationPolicy: NavigationPolicy = .standard
}
struct Bill: ResultRoute, NavigationPolicyProviding {
    typealias Result = Int
    var navigationPolicy: NavigationPolicy = .standard
}
/// 不申请硬件权限。用真实 UIKit 展示回调驱动采集，独立验证暂停、恢复和作用域最终回收。
@MainActor
private final class CaptureProbe {
    private(set) var running = false
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var closed = false

    func start() {
        guard !closed, !running else { return }
        running = true
        starts += 1
    }

    func stop() {
        guard running else { return }
        running = false
        stops += 1
    }

    func close() {
        stop()
        closed = true
    }
}

private final class OrderPage: UIViewController {
    let capture = CaptureProbe()

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        capture.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        capture.stop()
    }
}

@RouteProvider(Shop.self)
enum ShopRoutes {
    @Route
    static func order(_ r: Order, context: RouteContext) throws -> UIViewController {
        Ledger.made += 1
        let page = OrderPage()
        try context.onRelease { [capture = page.capture] in
            capture.close()
            Ledger.released += 1
        }
        return page
    }
}
@RouteProvider(Bank.self)
enum BankRoutes {
    @Route
    static func bill(_ r: Bill, context: RouteContext) throws -> UIViewController {
        Ledger.made += 1
        try context.onRelease { Ledger.released += 1 }
        return UIViewController()
    }
}
private final class WeakProbe<T: AnyObject> {
    weak var value: T?
    init(_ value: T?) { self.value = value }
}

private func retainedOptions() -> ModoraConfiguration {
    var config = ModoraConfiguration()
    config.navigation.retainsSubApplications = true
    return config
}

/// 对比默认模式与显式保活，防止无意改变依赖原有独占资源交接顺序的旧应用。
@MainActor
func legacyLifecycle(_ w: UIWindow) async throws {
    Audit.trace = []
    let m = ModoraManager(types: [Shop.self, ShopRoutes.self, Bank.self, BankRoutes.self])
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    let n = UINavigationController(rootViewController: UIViewController())
    w.rootViewController = n
    await settle(220)
    try check(m.attach(n, synchronization: .hostEvents), "legacy attach")
    m.navigationAttachment?.animate = false
    _ = try await m.openAndWait(Order())
    _ = try await m.openAndWait(Bill())
    try check(
        Audit.trace == ["A+", "A!", "A-", "B+", "A.", "B!"] && m.liveVisits.isEmpty
            && Ledger.live == 1,
        "legacy route exit before enter"
    )
    m.disconnect()
    await m.waitUntilIdle()
    try check(Ledger.live == 0, "legacy close")
}

/// 模拟订单、原生详情和支付三层页面，检查失败回滚、保活和恢复后权限。
@MainActor
func lifecycleCase(_ w: UIWindow) async throws {
    Audit.trace = []
    let m = ModoraManager(
        types: [Shop.self, ShopRoutes.self, Bank.self, BankRoutes.self, Payments.self],
        configuration: retainedOptions()
    )
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    let root = UIViewController(), n = Nav(rootViewController: root)
    w.rootViewController = n
    await settle(185)
    try check(m.attach(n, synchronization: .hostEvents), "host events")
    m.navigationAttachment?.animate = false
    let a = m.descriptor(for: Shop.self)!, b = m.descriptor(for: Bank.self)!
    let token = try await m.openAndWait(Order())
    let first = n.topViewController!, router = m.currentRouter!, x = UIViewController()
    let shop = WeakProbe(m.instances[a.id] as? Shop)
    let originalScope = WeakProbe(m.pageScope)
    guard let page = first as? OrderPage else { throw CancellationError() }
    let capture = page.capture
    try check(capture.running && capture.starts == 1, "capture starts on appearance")

    // 故意让模拟服务忽略取消，直到同一个 VC 恢复后才返回。验证框架还能拒绝迟到的路由。
    var complete: CheckedContinuation<Void, Never>?
    var received = false
    let oldRequest = router.task {
        await withCheckedContinuation { complete = $0 }
        received = true
        router.open(Bill())
    }
    for _ in 0..<200 where complete == nil { await settle(10) }
    try check(complete != nil, "order request in flight")
    n.pushViewController(x, animated: false)
    m.navigation.didChangeStack(in: n)
    await settle(160)
    Audit.reject = true
    let denied = try? await m.openAndWait(Bill())
    Audit.reject = false
    try check(
        denied == nil && Audit.trace == ["A+", "A!"] && m.presentationID == token
            && n.topViewController === x && Ledger.live == 1,
        "validation rollback"
    )
    n.mode = 1
    let failed = try? await m.openAndWait(Bill())
    n.mode = 0
    try check(
        failed == nil && Ledger.live == 1 && m.pageScope === originalScope.value
            && Audit.trace.count == 2,
        "host rollback"
    )
    let bill = try await m.openAndWait(Bill())
    let second = n.topViewController!
    try check(
        n.viewControllers == [root, first, x, second] && Ledger.live == 2
            && Audit.trace == ["A+", "A!", "B+", "B!"],
        "route A X B retains A"
    )
    try check(
        !capture.running && !capture.closed && capture.stops == 1,
        "retained source pauses capture without closing"
    )
    m.handleMemoryPressure()
    m.unload(a)
    await m.waitUntilIdle()
    try check(
        shop.value != nil && m.instances[a.id] === shop.value && originalScope.value != nil
            && m.canOpen(Order()) && m.presentationID == bill && router.task({}) == nil,
        "memory pressure and safe unload"
    )
    _ = try await m.openAndWait(Order())
    try check(Audit.trace.count == 4 && Ledger.live == 3, "nested A B A no repeat")
    let locked = n.topViewController
    Audit.reject = true
    try check(!m.navigation.shouldPop(in: n), "validated native return gated")
    m.goBack()
    await m.waitUntilIdle()
    await settle(150)
    try check(
        n.topViewController === locked && Ledger.live == 3
            && m.retainedPresentations.last?.token == bill && Audit.trace.count == 4,
        "return denial preserves retry"
    )
    Audit.reject = false
    m.goBack()
    await m.waitUntilIdle()
    await settle(150)
    try check(
        m.presentationID == bill && n.topViewController === second && Audit.trace.count == 4
            && Ledger.live == 2,
        "nested back to B"
    )
    n.popViewController(animated: false)
    m.navigation.didChangeStack(in: n)
    await settle(230)
    await m.waitUntilIdle()
    try check(
        n.topViewController === x && m.presentationID == token
            && m.pageScope === originalScope.value && router.task({}) == nil && Ledger.live == 1
            && Audit.trace.suffix(2) == ["B-", "B."],
        "return under X"
    )
    n.popViewController(animated: false)
    m.navigation.didChangeStack(in: n)
    await settle(150)
    try check(
        n.topViewController === first && router.task({}) != nil && Audit.trace.count == 6,
        "restore A identity and authority"
    )
    try check(capture.running && capture.starts == 2, "same page resumes capture once")
    complete?.resume()
    await oldRequest?.value
    await m.waitUntilIdle()
    try check(
        received && oldRequest?.isCancelled == true && m.presentationID == token
            && n.topViewController === first && Ledger.live == 1 && Audit.trace.count == 6,
        "late order response cannot open payment on restored page"
    )
    m.open(b)
    await m.waitUntilIdle()
    await settle(150)
    try check(capture.closed && !capture.running && capture.stops == 2, "final exit closes capture")
    try check(
        m.activeModuleID == b.id && Ledger.live == 0
            && Audit.trace.suffix(4) == ["A-", "B+", "A.", "B!"],
        "explicit application switch order"
    )
    m.disconnect()
    await m.waitUntilIdle()
    try check(
        Audit.trace.suffix(2) == ["B-", "B."] && shop.value == nil && originalScope.value == nil,
        "disconnect exits once and frees instance and scope"
    )
}
/// 显式切回同一实例、多个 Tab 共享实例，以及级联卸载最后一个结果页面。
@MainActor
func switchEdges(_ w: UIWindow) async throws {
    for i in 0..<3 {
        Audit.trace = []
        let tabs = UITabBarController()
        let l = UINavigationController(rootViewController: UIViewController()),
            r = UINavigationController(rootViewController: UIViewController())
        tabs.viewControllers = [l, r]
        w.rootViewController = tabs
        await settle(245)
        let m = ModoraManager(
            types: [Shop.self, ShopRoutes.self, Bank.self, BankRoutes.self],
            configuration: retainedOptions()
        )
        m.connect(SceneContext())
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        try check(m.attach(l, synchronization: .hostEvents), "edge host")
        m.navigationAttachment?.animate = false
        let a = m.descriptor(for: Shop.self)!, b = m.descriptor(for: Bank.self)!
        let token = try await m.openAndWait(Order())
        var cancelled = false
        if i == 2 {
            Task { @MainActor in
                do { _ = try await m.openForResult(Bill()) } catch is CancellationError {
                    cancelled = true
                } catch { log("unexpected result failure") }
            }
            await settle(230)
            try check(m.activeModuleID == b.id && Ledger.live == 2, "pending result registered")
        } else {
            _ = try await m.openAndWait(Bill())
        }
        if i == 0 {
            m.open(a)
            await m.waitUntilIdle()
            try check(
                m.activeModuleID == a.id && m.moduleStates[a.id] == .active
                    && Audit.trace == ["A+", "A!", "B+", "B!", "B-", "B."] && Ledger.live == 0,
                "switch home to retained A"
            )
        } else if i == 1 {
            tabs.selectedIndex = 1
            await settle(250)
            try check(m.attach(r, synchronization: .hostEvents), "second host")
            m.navigationAttachment?.animate = false
            _ = try await m.openAndWait(Order())
            m.open(b)
            await m.waitUntilIdle()
            try check(
                Audit.trace.count == 4 && m.moduleStates[a.id] == .active
                    && m.activeModuleID == b.id,
                "other tab still owns A"
            )
            tabs.selectedIndex = 0
            await settle(230)
            try check(m.attach(l, synchronization: .hostEvents), "return left tab")
            m.goBack()
            await m.waitUntilIdle()
            try check(
                m.presentationID == token && m.moduleStates[b.id] == .active
                    && Audit.trace.count == 4,
                "other tab still owns B"
            )
        } else {
            m.unload(m.descriptor(for: BankRoutes.self)!, policy: .cascade)
            await m.waitUntilIdle()
            await settle(160)
            try check(
                cancelled && m.presentationID == nil && !m.canGoBack && Ledger.live == 0
                    && l.viewControllers.count == 1 && m.liveVisits.isEmpty,
                "cascade route group ends segment"
            )
        }
        m.disconnect()
        await m.waitUntilIdle()
        try check(
            m.liveVisits.isEmpty && Ledger.live == 0 && Audit.trace.filter { $0 == "A." }.count == 1
                && Audit.trace.filter { $0 == "B." }.count == 1,
            "last visit balanced"
        )
    }
}
struct SwiftOrder: ModuleRoute, NavigationPolicyProviding {
    var navigationPolicy: NavigationPolicy { .standard }
}
struct SwiftBill: ModuleRoute, NavigationPolicyProviding {
    let label: ScreenStore
    var navigationPolicy: NavigationPolicy { .standard }
}
@RouteProvider(Shop.self)
enum ShopViews {
    @Route
    static func order(_ r: SwiftOrder) -> AnyView { AnyView(Text("Shop")) }
}
@RouteProvider(Bank.self)
enum BankViews {
    @Route
    static func bill(_ r: SwiftBill) -> AnyView { AnyView(PrivateLeaf(store: r.label)) }
}
@MainActor
func typedOwners(_ w: UIWindow) async throws {
    Audit.trace = []
    let session = NavigationSession(), original = Store()
    var config = retainedOptions()
    config.navigation.retention = .retained(maximumDepth: 8)
    let m = ModoraManager(
        types: [Shop.self, ShopViews.self, Bank.self, BankViews.self],
        configuration: config,
        navigator: session
    )
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    let adapter = PathModel(
        session,
        read: { original.items },
        write: { original.items = $0 },
        embed: Screen.visit,
        extract: {
            if case .visit(let token) = $0 { return token }
            return nil
        }
    )
    try check(adapter.attach(m), "SwiftUI app attach")
    w.rootViewController = UIHostingController(rootView: Host(bridge: adapter, m: m))
    await settle(380)
    let a = try await m.openAndWait(SwiftOrder())
    await settle()
    adapter.binding.wrappedValue.append(.other)
    await settle()
    let label = ScreenStore()
    let b = try await m.openAndWait(SwiftBill(label: label))
    await settle()
    try check(
        adapter.path == [.host, .visit(a), .other, .visit(b)] && label.label?.window === w
            && Audit.trace.count == 4,
        "SwiftUI cross owner mounted"
    )
    m.goBack()
    await m.waitUntilIdle()
    await settle()
    try check(
        adapter.path == [.host, .visit(a), .other] && m.presentationID == a
            && m.currentRouter?.task({}) == nil && Audit.trace.suffix(2) == ["B-", "B."],
        "SwiftUI return under X"
    )
    adapter.binding.wrappedValue.removeLast()
    await settle()
    try check(m.currentRouter?.task({}) != nil && Audit.trace.count == 6, "SwiftUI resume A")
    adapter.close()
    await m.waitUntilIdle()
    try check(m.liveVisits.isEmpty && Audit.trace.suffix(2) == ["A-", "A."], "SwiftUI release")
}
@MainActor
func hiddenValidation(_ w: UIWindow) async throws {
    Audit.trace = []
    let tabs = UITabBarController()
    let l = UINavigationController(rootViewController: UIViewController()),
        r = UINavigationController(rootViewController: UIViewController())
    tabs.viewControllers = [l, r]
    w.rootViewController = tabs
    await settle(240)
    let m = ModoraManager(
        types: [Shop.self, ShopRoutes.self, Bank.self, BankRoutes.self],
        configuration: retainedOptions()
    )
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    try check(m.attach(l, synchronization: .hostEvents), "left attached")
    m.navigationAttachment?.animate = false
    _ = try await m.openAndWait(Bill())
    _ = try await m.openAndWait(Order())
    tabs.selectedIndex = 1
    await settle(280)
    try check(m.attach(r, synchronization: .hostEvents), "right attached")
    m.navigationAttachment?.animate = false
    let tok = try await m.openAndWait(Order())
    Audit.reject = true
    l.setViewControllers(Array(l.viewControllers.dropLast()), animated: false)
    m.navigation.didChangeStack(in: l)
    await settle(400)
    await m.waitUntilIdle()
    try check(
        m.presentationID == tok && l.viewControllers.count == 1 && Ledger.live == 1
            && m.inactivePages.isEmpty && Audit.trace.suffix(2) == ["B-", "B."],
        "hidden validated return evicted only left"
    )
    m.disconnect()
    await m.waitUntilIdle()
    try check(m.liveVisits.isEmpty && Ledger.live == 0, "last window clean")
    Audit.reject = false
}

/// 同一进程、同一栈适配器对比两种模式，关闭动画并去掉首轮预热。
/// 只断言身份和释放，模拟器调度耗时只作记录，不能作为 CI 固定阈值。
@MainActor
func repeatedVisits(_ window: UIWindow) async throws {
    for enabled in [false, true] {
        var options = ModoraConfiguration()
        options.navigation.retainsSubApplications = enabled
        let manager = ModoraManager(
            types: [Shop.self, ShopRoutes.self, Bank.self, BankRoutes.self],
            configuration: options
        )
        manager.connect(SceneContext())
        manager.transition(to: .foregroundActive)
        await manager.waitUntilIdle()
        let navigation = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = navigation
        await settle(200)
        try check(manager.attach(navigation, synchronization: .hostEvents), "round trip attach")
        manager.navigationAttachment?.animate = false
        Audit.measuring = true
        defer { Audit.measuring = false }
        _ = try await manager.openAndWait(Order())
        let original = WeakProbe(navigation.topViewController)
        let initial = Ledger.made
        var samples: [UInt64] = []
        let iterations = 50
        for index in 0...iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = try await manager.openAndWait(Bill())
            manager.goBack()
            await manager.waitUntilIdle()
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            if index > 0 { samples.append(elapsed) }
            guard manager.activeModuleID == ObjectIdentifier(Shop.self), Ledger.live == 1,
                navigation.viewControllers.count == 2,
                (!enabled || navigation.topViewController === original.value)
            else { throw Issue(name: "round trip lost owner at iteration \(index)") }
        }
        try check(
            Ledger.made - initial == (iterations + 1) * (enabled ? 1 : 2),
            "round trip construction count"
        )
        log(
            "ROUNDTRIP retained=\(enabled) samples=\(iterations) median_ns=\(samples.sorted()[iterations/2]) builds=\(Ledger.made-initial)"
        )
        manager.disconnect()
        await manager.waitUntilIdle()
        try check(manager.liveVisits.isEmpty && Ledger.live == 0, "round trip scopes released")
    }
}

/// 宿主删掉原生中间页时 UIKit 不一定派发 didShow。显式通知应只更新物理
/// 快照，不能释放两端的访问，也不能改变当前结果的归属。
@MainActor
func removeNativeMiddle(_ window: UIWindow) async throws {
    Audit.trace = []
    let m = ModoraManager(
        types: [Shop.self, ShopRoutes.self, Bank.self, BankRoutes.self],
        configuration: retainedOptions()
    )
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    let n = UINavigationController(rootViewController: UIViewController())
    window.rootViewController = n
    await settle(200)
    try check(m.attach(n, synchronization: .hostEvents), "middle removal host")
    m.navigationAttachment?.animate = false
    let first = try await m.openAndWait(Order())
    let detail = UIViewController()
    n.pushViewController(detail, animated: false)
    m.navigation.didChangeStack(in: n)
    await settle(130)
    let last = try await m.openAndWait(Bill())
    n.setViewControllers(n.viewControllers.filter { $0 !== detail }, animated: false)
    m.navigation.didChangeStack(in: n)
    await settle(150)
    try check(
        m.presentationID == last && m.permitsHostAction && Ledger.live == 2,
        "remove native middle without exit"
    )
    m.goBack()
    await m.waitUntilIdle()
    try check(m.presentationID == first && Ledger.live == 1, "back after native middle removal")
    m.disconnect()
    await m.waitUntilIdle()
    try check(m.liveVisits.isEmpty && Ledger.live == 0, "middle removal clean")
}

/// 将重入安排在候选确认后、旧作用域进入历史前。结果接收者必须被取消，
/// 下一次访问不能复用旧访问数。另在 UIKit 改栈前撤销原生来源。
@MainActor
func entryReentry(_ window: UIWindow) async throws {
    for disconnect in [false, true] {
        Audit.trace = []
        let m = ModoraManager(
            types: [Shop.self, ShopRoutes.self, Bank.self, BankRoutes.self],
            configuration: retainedOptions()
        )
        m.connect(SceneContext())
        m.transition(to: .foregroundActive)
        await m.waitUntilIdle()
        let n = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = n
        await settle(200)
        try check(m.attach(n, synchronization: .hostEvents), "reentrant host")
        m.navigationAttachment?.animate = false
        var cancelled = false
        Task { @MainActor in
            do { _ = try await m.openForResult(Order()) } catch is CancellationError {
                cancelled = true
            } catch { log("unexpected order failure") }
        }
        for _ in 0..<200 where m.presentationID == nil { await settle(10) }
        await m.waitUntilIdle()
        try check(m.presentationID != nil && Ledger.live == 1, "order result pending")
        let session = m.navigationAttachment!.session
        let stage = session.prepareHost!
        let x = UIViewController()
        n.pushViewController(x, animated: false)
        m.navigation.didChangeStack(in: n)
        await settle(130)
        var intercepted = false
        session.prepareHost = { page in
            intercepted = true
            n.popViewController(animated: false)
            return try await stage(page)
        }
        let stale = try? await m.openAndWait(Bill())
        session.prepareHost = stage
        try check(
            intercepted && stale == nil && Ledger.live == 1 && n.viewControllers.count == 2,
            "UIKit origin lost before write"
        )
        await settle(140)
        Audit.onBankEntry = { [weak m] in
            if disconnect { m?.disconnect() } else { m?.resetSession() }
        }
        _ = try? await m.openAndWait(Bill())
        Audit.onBankEntry = nil
        await m.waitUntilIdle()
        for _ in 0..<100 where !cancelled { await settle(10) }
        try check(
            cancelled && Ledger.live == 0 && m.liveVisits.isEmpty
                && Audit.trace.filter { $0 == "A." }.count == 1,
            "entry interruption cleans old result and both scopes"
        )
        if !disconnect {
            _ = try await m.openAndWait(Order())
            try check(Audit.trace.filter { $0 == "A!" }.count == 2, "fresh entry after reset")
            m.disconnect()
            await m.waitUntilIdle()
        }
    }
}

/// 普通子任务继承页面凭据，父任务提前结束后不再位于取消列表中。
/// 在原生覆盖并恢复后才唤醒子任务，确保旧凭据不会重新变成有效。
@MainActor
private func inheritedTask(
    _ manager: ModoraManager
) async throws -> @MainActor () async throws -> Void {
    var gate: CheckedContinuation<Void, Never>?
    var child: Task<Bool, Never>?
    let parent = manager.currentRouter?.task {
        child = Task { @MainActor in
            await withCheckedContinuation { gate = $0 }
            return manager.acceptsInput
        }
    }
    await parent?.value
    for _ in 0..<200 where gate == nil { await settle(10) }
    guard let gate, let child else { throw Issue(name: "inherited task did not start") }
    return {
        gate.resume()
        let accepted = await child.value
        try check(!accepted && !child.isCancelled, "inherited task rejected after native cover")
    }
}

/// 默认模式下，右侧 Tab 切换子应用可改变模块状态，但不应破坏左栈同入口的返回。
@MainActor
func legacyTabs(_ window: UIWindow) async throws {
    Audit.trace = []
    let tabs = UITabBarController()
    let left = UINavigationController(rootViewController: UIViewController())
    let right = UINavigationController(rootViewController: UIViewController())
    tabs.viewControllers = [left, right]
    window.rootViewController = tabs
    await settle(240)
    let m = ModoraManager(types: [Shop.self, ShopRoutes.self, Bank.self, BankRoutes.self])
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    try check(m.attach(left, synchronization: .hostEvents), "legacy left")
    m.navigationAttachment?.animate = false
    let a = try await m.openAndWait(Order())
    _ = try await m.openAndWait(Order())
    tabs.selectedIndex = 1
    await settle(250)
    try check(m.attach(right, synchronization: .hostEvents), "legacy right")
    m.navigationAttachment?.animate = false
    _ = try await m.openAndWait(Order())
    m.open(m.descriptor(for: Bank.self)!)
    await m.waitUntilIdle()
    try check(m.activeModuleID == ObjectIdentifier(Bank.self), "legacy right switched")
    tabs.selectedIndex = 0
    await settle(250)
    try check(m.attach(left, synchronization: .hostEvents), "legacy left reselected")
    m.goBack()
    await m.waitUntilIdle()
    try check(m.presentationID == a && left.viewControllers.count == 2, "legacy same owner back")
    m.disconnect()
    await m.waitUntilIdle()
    try check(Ledger.live == 0, "legacy tab cleanup")
}
