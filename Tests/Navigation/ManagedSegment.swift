import SwiftUI
import UIKit
import ModoraModule
import ModoraRouter
import ModoraPresentation
struct Visit: CallbackRoute, NavigationPolicyProviding {
    typealias Callbacks = (Int) -> Void
    var navigationPolicy: NavigationPolicy = .standard
}
struct Abandon: ModuleRoute { let close: @MainActor () -> Void }
struct Answer: ResultRoute { typealias Result = Int }
struct Leaf: ModuleRoute { let page: AnyView }
@MainActor
enum Ledger {
    static var made = 0, released = 0
    static var live: Int { made - released }
}
@RouteProvider
enum Pages {
    @Route
    static func abandon(_ route: Abandon) throws -> UIViewController {
        route.close()
        throw CancellationError()
    }
    @Route
    static func vc(_ r: Visit, context: RouteContext) throws -> UIViewController {
        Ledger.made += 1
        try context.onRelease { Ledger.released += 1 }
        return UIViewController()
    }
    @Route
    static func answer(_ r: Answer, context: RouteContext) throws -> UIViewController {
        Ledger.made += 1
        try context.onRelease { Ledger.released += 1 }
        return UIViewController()
    }
    @Route
    static func ui(_ r: Leaf, context: RouteContext) throws -> AnyView {
        Ledger.made += 1
        try context.onRelease { Ledger.released += 1 }
        return r.page
    }
}
enum Screen: Hashable {
    case host, other
    case visit(UUID)
}
typealias PathModel = SwiftUINavigationAdapter<Screen>
@MainActor
struct Host: View {
    @ObservedObject
    var bridge: PathModel
    @ObservedObject
    var m: ModoraManager
    var body: some View {
        NavigationStack(path: bridge.binding) {
            Text("root").navigationDestination(for: Screen.self) { item in
                switch item {
                case .visit(let id):
                    ModoraPageView(m, id: id).navigationBarBackButtonHidden(bridge.controlled)
                default: Text("host")
                }
            }
        }
    }
}
struct Issue: Error { let name: String }
@MainActor
func check(_ result: Bool, _ msg: String) throws {
    if !result { throw Issue(name: msg) }
    log("PASS " + msg)
}
@MainActor
func make(_ s: NavigationSession, _ retained: Bool = true) async -> ModoraManager {
    var c = ModoraConfiguration()
    if retained { c.navigation.retention = .retained(maximumDepth: 8) }
    let m = ModoraManager(types: [Pages.self], configuration: c, navigator: s)
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    return m
}
/// 按真实控制器身份验证裁剪、覆盖、整段退出、解绑后的回调和重复挂载。
@MainActor
func stack(_ w: UIWindow, _ automatic: Bool) async throws {
    let m = ModoraManager(types: [Pages.self])
    m.connect(SceneContext())
    m.transition(to: .foregroundActive)
    await m.waitUntilIdle()
    let host = UIViewController(), n = UINavigationController(rootViewController: host)
    w.rootViewController = n
    await settle(180)
    for round in 0..<40 {
        try check(
            m.attach(n, synchronization: automatic ? .automatic : .hostEvents),
            "attach stack \(round) automatic=\(automatic)"
        )
        m.navigationAttachment?.animate = false
        var capture: Capture? = Capture()
        weak let weakCapture = capture
        let id = try await m.open(Visit(), callbacks: { [capture] i in capture?.hits += i }).value()
        capture = nil
        weak let original = m.currentPage as? UIViewController
        let old = m.currentRouter!
        _ = try await m.openAndWait(Visit())
        _ = try await m.openAndWait(Visit())
        try check(
            !old.emit(Visit.self, value: 1) && original?.parent === n,
            "covered page suspended"
        )
        n.setViewControllers([host, original!, n.topViewController!], animated: false)
        if !automatic { m.navigation.didChangeStack(in: n) }
        // 便捷模式在主循环休眠前采样，不能假定机器繁忙时 55 ms 内一定经过完整一轮。
        // 这里只读取账本，不能通过调用导航入口主动触发核对，否则会掩盖监听遗漏。
        guard let budget = m.navigationAttachment?.transitionBudget else {
            throw CancellationError()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        while Ledger.live != 2 && ProcessInfo.processInfo.systemUptime < deadline {
            await settle(10)
        }
        try check(
            Ledger.live == 2 && m.retainedPresentations.first?.token == id,
            "silent removal preserves prefix"
        )
        let cover = UIViewController()
        n.pushViewController(cover, animated: false)
        try check(m.currentRouter?.task({}) == nil, "host cover revokes authority")
        n.popViewController(animated: false)
        n.popToRootViewController(animated: false)
        if !automatic { m.navigation.didChangeStack(in: n) }
        await settle(75)
        await m.waitUntilIdle()
        await m.detach()
        try check(
            Ledger.live == 0 && weakCapture == nil && original == nil
                && n.viewControllers == [host],
            "release callbacks, controllers and scope"
        )
    }
}
@MainActor
final class Capture { var hits = 0 }
@MainActor
func path(_ w: UIWindow) async throws {
    let s = NavigationSession(), m = await make(s), first = ScreenStore(), last = ScreenStore()
    let original = Store()
    let model = PathModel(
        s,
        read: { original.items },
        write: { original.items = $0 },
        embed: Screen.visit,
        extract: {
            if case .visit(let id) = $0 { return id }
            return nil
        }
    )
    original.changed = { [weak model] in model?.observedChange() }
    model.attach(m)
    model.binding.wrappedValue = [.host, .other]
    try check(original.items == [.host, .other], "host binding writable before entry")
    model.binding.wrappedValue = [.host]
    w.rootViewController = UIHostingController(rootView: Host(bridge: model, m: m))
    await settle(240)
    let a = try await m.openAndWait(Leaf(page: AnyView(PrivateLeaf(store: first))))
    await settle(550)
    let c = try await m.openAndWait(Leaf(page: AnyView(Detail(store: last))))
    await settle(550)
    try check(
        model.path == [.host, .visit(a), .visit(c)] && last.close != nil
            && first.label?.window == nil,
        "typed SwiftUI host route projection"
    )
    let stale = model.binding
    m.open(Leaf(page: AnyView(Text("temp"))))
    m.goBack()
    await m.waitUntilIdle()
    await settle(420)
    stale.wrappedValue = [.host]
    try check(
        m.presentationID == c && model.path.count == 3 && Ledger.live == 2,
        "same path new activation rejects stale Binding"
    )
    m.setBackHandler { _ in false }
    await settle(450)
    m.goBack()
    await m.waitUntilIdle()
    try check(
        model.controlled && model.path == [.host, .visit(a), .visit(c)] && m.presentationID == c,
        "SwiftUI guard changes permission without remounting"
    )
    model.binding.wrappedValue = [.host]
    try check(
        original.items == [.host, .visit(a), .visit(c)] && m.presentationID == c,
        "controlled Binding prevents crossing root"
    )
    original.items = [.host]
    try check(
        original.items == [.host, .visit(a), .visit(c)] && m.presentationID == c,
        "controlled host writer prevents crossing root"
    )
    m.setBackHandler(nil)
    await settle(650)
    let r = Review()
    m.setRouteInterceptors([r])
    last.close?()
    await settle(610)
    log(
        "detail held=\(r.pending != nil) mounts=\(first.mounts) visible=\(first.label?.window != nil) path=\(model.path.count) review=\(r.calls)"
    )
    try check(
        r.pending != nil && first.label?.window == nil && first.mounts == 1,
        "real SwiftUI dismiss pending no private remount"
    )
    r.resolve(true)
    await m.waitUntilIdle()
    await settle(520)
    try check(
        m.presentationID == a && first.label?.window != nil && r.calls == 1,
        "SwiftUI confirmed target"
    )
    model.binding.wrappedValue = [.host]
    await m.waitUntilIdle()
    await settle(520)
    try check(
        m.currentPage == nil && model.path == [.host] && Ledger.live == 0,
        "SwiftUI suffix removed keeping prefix"
    )
    model.binding.wrappedValue = [.host, .other]
    try check(original.items == [.host, .other], "external binding writable after closing")
    model.binding.wrappedValue = [.host]
    for direct in [false, true] {
        _ = try await m.openAndWait(Leaf(page: AnyView(Text("one"))))
        _ = try await m.openAndWait(Leaf(page: AnyView(Text("two"))))
        await settle(450)
        model.binding.wrappedValue = Array(model.path.dropLast())
        await settle(70)
        try check(r.pending != nil, "SwiftUI secondary review")
        if direct {
            original.items = [.host]
        } else {
            model.attach(m)
            model.binding.wrappedValue = [.host]
        }
        try check(
            model.binding.wrappedValue == [.host],
            "exit before review settles direct=\(direct)"
        )
        r.resolve(!direct)
        await m.waitUntilIdle()
        try check(
            m.currentPage == nil && Ledger.live == 0 && original.items == [.host],
            "SwiftUI entire exit during review"
        )
    }
    m.setRouteInterceptors([])
    _ = try await m.openAndWait(Leaf(page: AnyView(Text("host write"))))
    original.items = [.host]
    await m.waitUntilIdle()
    try check(
        m.currentPage == nil && Ledger.live == 0 && original.items == [.host],
        "external host path write clears segment"
    )
}
@MainActor
func suite(_ w: UIWindow) async throws {
    try await stack(w, true)
    try await stack(w, false)
    try await bindingBoundaries(w)
    try await path(w)
    try check(Ledger.made == Ledger.released, "ledger \(Ledger.made)/\(Ledger.released)")
}
@MainActor
final class Store {
    var changed: (() -> Void)?
    var items: [Screen] = [.host] { didSet { changed?() } }
}
@MainActor
func hostStack(_ manager: ModoraManager) -> Host {
    let store = Store()
    store.items = []
    let adapter = PathModel(
        (manager.navigator as! NavigationSession),
        read: { store.items },
        write: { store.items = $0 },
        embed: Screen.visit,
        extract: {
            if case .visit(let id) = $0 { return id }
            return nil
        }
    )
    adapter.attach(manager)
    return Host(bridge: adapter, m: manager)
}

/// 已离栈的 UI 不能被失败的候选事务或同步重入的预览工厂重新挂载。
@MainActor
func bindingBoundaries(_ window: UIWindow) async throws {
    let session = NavigationSession(), m = await make(session),
        adapter = UIKitNavigationAdapter(session)
    let prefix = UIViewController(), nav = UINavigationController(rootViewController: prefix)
    window.rootViewController = nav
    await settle(180)
    adapter.attach(nav, to: m)
    _ = try await m.openAndWait(Visit())
    _ = try await m.openAndWait(Visit())
    do { _ = try await m.openAndWait(Abandon(close: { adapter.close() })) } catch {}
    await m.waitUntilIdle()
    try check(
        nav.viewControllers == [prefix] && Ledger.live == 0 && m.presentationID == nil
            && !m.diagnosticSnapshot().awaitingNavigationReview,
        "rollback cannot revoke segment cleanup"
    )
    let store = Store()
    func model() -> PathModel {
        PathModel(
            session,
            read: { store.items },
            write: { store.items = $0 },
            embed: Screen.visit,
            extract: {
                if case .visit(let id) = $0 { return id }
                return nil
            }
        )
    }
    let a = model(), b = model()
    a.attach(m)
    let old = a.binding
    b.attach(m)
    old.wrappedValue = [.other]
    try check(store.items == [.host], "empty stale binding cannot overwrite new owner")
    let id = try await m.openAndWait(Leaf(page: AnyView(Text("guarded"))))
    m.setBackHandler { _ in false }
    let late = model()
    late.attach(m)
    late.binding.wrappedValue = [.host, .visit(id), .other]
    try check(store.items == [.host, .visit(id), .other], "late adapter accepts host suffix")
    let replacement = model()
    replacement.attach(m)
    try check(
        store.items == [.host, .visit(id), .other],
        "reattach retains segment insertion point"
    )
    // 外部协调器可以先移除自己的页面。旧绑定不得借相同的访问回执覆盖新路径。
    let prior = replacement.binding
    store.items = [.host, .visit(id)]
    replacement.observedChange()
    prior.wrappedValue = [.host, .visit(id), .other, .other]
    try check(store.items == [.host, .visit(id)], "ignore stale suffix writer")
    replacement.binding.wrappedValue = [.host, .visit(id), .other]
    try check(store.items == [.host, .visit(id), .other], "binding follows coordinator changes")
    store.items = [.host]
    replacement.observedChange()
    try check(
        store.items == [.host, .visit(id), .other],
        "controlled write preserves foreign suffix"
    )
    replacement.close()
    await m.waitUntilIdle()
    try check(store.items == [.host, .other] && Ledger.live == 0, "close preserves foreign suffix")
}
