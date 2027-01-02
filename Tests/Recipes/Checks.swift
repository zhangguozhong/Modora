import Foundation
import Modora

private struct Cart: ModuleRoute {}
private struct Payment: ModuleRoute { let id: String }
private struct Unregistered: ModuleRoute {}

/// 用独立消费者注册路由，避免测试依赖框架的内部类型或真实网络服务。
@MainActor
private final class Store: SubApplication {
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Cart.self) { (_: Store, _, router) in router },
            ModuleDestination(Payment.self) { (_: Store, route, _) in route.id },
            ModuleDestination(ChooseCity.self) { (_: Store, _, router) in router }
        ]
    }
}

private struct PrepareRoute: ModuleRoute {}

@MainActor
private final class PreparingStore: SubApplication {
    static var onPrepare: @MainActor () async -> Void = {}
    static var destinations: [ModuleDestination] {
        [ModuleDestination(PrepareRoute.self) { (_: PreparingStore, _, router) in router }]
    }
    func prepare() async throws {
        await Self.onPrepare()
        throw CancellationError()
    }
}

@main
struct RecipeChecks {
    @MainActor
    static func main() async throws {
        let manager = ModoraManager(types: [Store.self])
        let first = try await manager.openAndWait(Cart())
        let router = manager.currentRouter!
        let key = UUID()
        let checkout = Checkout(idempotencyKey: key)
        var calls = 0
        let create: @MainActor (UUID) async throws -> String = { received in
            precondition(received == key)
            calls += 1
            return received.uuidString
        }

        // 先模拟不响应取消的服务。旧响应抵达时，新一轮请求已经启动。
        var late: CheckedContinuation<String, Never>?
        checkout.start(
            router: router,
            submit: { _ in
                await withCheckedContinuation { late = $0 }
            },
            payment: Payment.init
        )
        await until { late != nil }
        precondition(late != nil)
        checkout.disappeared()
        checkout.start(router: router, submit: create, payment: { _ in Unregistered() })
        checkout.start(router: router, submit: create, payment: Payment.init)
        late?.resume(returning: "stale")
        await wait(checkout)
        precondition(checkout.phase == .navigationFailed && calls == 1)
        precondition(manager.presentationID == first)
        checkout.start(router: router, submit: create, payment: Payment.init)
        await wait(checkout)
        precondition(checkout.phase == .idle && calls == 1)
        precondition(manager.currentPage as? String == key.uuidString)
        print("PASS checkout cancellation, duplicate tap and navigation-only retry")

        checkout.start(router: router, submit: create, payment: Payment.init)
        precondition(checkout.phase == .unavailable && calls == 1)

        // 模块准备期间等待同一管理器的导航会失败，不能让尚未完成的支付请求继续入栈。
        let nested = Checkout(idempotencyKey: UUID())
        let nestedManager = ModoraManager(types: [Store.self, PreparingStore.self])
        let original = try await nestedManager.openAndWait(Cart())
        let nestedRouter = nestedManager.currentRouter!
        PreparingStore.onPrepare = {
            nested.start(router: nestedRouter, submit: { $0.uuidString }, payment: Payment.init)
            await wait(nested)
        }
        _ = try? await nestedManager.openAndWait(PrepareRoute())
        PreparingStore.onPrepare = {}
        await nestedManager.waitUntilIdle()
        precondition(
            nested.phase == .navigationFailed && nestedManager.presentationID == original,
            "phase=\(nested.phase) same=\(nestedManager.presentationID == original)"
        )
        print("PASS failed receipt wait cancels pending navigation")

        let flow = AddressEditFlow()
        do {
            try await flow.selection.open(from: router)
            preconditionFailure("已失效的来源不能打开选择器")
        } catch { precondition(!flow.selection.isSelecting) }
        let source = manager.currentRouter!
        var page: CitySelection? = flow.selection
        try await page?.open(from: source)
        let firstID = flow.selection.selectionID!
        page = nil
        let duplicate = try await flow.selection.open(from: source)
        precondition(!duplicate && flow.selection.isSelecting)
        let picker = manager.currentRouter!
        precondition(chooseCity("杭州", from: picker))
        precondition(!chooseCity("成都", from: picker) && flow.selection.city == "杭州")
        flow.selection.reset()
        precondition(flow.selection.city == nil && !flow.selection.isSelecting)
        try await flow.selection.open(from: picker)
        let secondID = flow.selection.selectionID!
        flow.selection.stopListening(for: firstID)
        precondition(chooseCity("上海", from: manager.currentRouter!) && flow.selection.city == "上海")
        let beforeCancel = manager.currentRouter!
        try await flow.selection.open(from: beforeCancel)
        let cancelledID = flow.selection.selectionID!
        manager.goBack()
        await manager.waitUntilIdle()
        flow.selection.stopListening(for: cancelledID)
        let reopened = try await flow.selection.open(from: manager.currentRouter!)
        precondition(reopened)
        flow.selection.stopListening(for: secondID)
        precondition(flow.selection.isSelecting)
        flow.selection.reset()
        precondition(!chooseCity("北京", from: manager.currentRouter!))
        print("PASS duplicate, rebuilt caller, one-shot delivery, reset and unsubscribe")

        // 两个窗口使用同一契约，解析结果必须各自归属。重置后旧模型不能读取新会话。
        func window(_ title: String) -> ModoraManager {
            ModoraManager(
                types: [],
                services: [
                    ServiceFactory(WindowLabel.self, scope: .scene) { WindowLabel(text: title) },
                    ServiceFactory(AccountLabel.self, scope: .session) { AccountLabel(text: title) }
                ]
            )
        }
        let left = window("left")
        let right = window("right")
        let a = try WindowServices.create(in: left)
        let b = try WindowServices.create(in: right)
        precondition(a.windowTitle == "left" && b.windowTitle == "right")
        let title = try await a.accountTitle()
        precondition(title == "left")
        var current = true
        try await a.loadProfile(
            fetch: { account in
                await Task.yield()
                current = false
                return account
            },
            isCurrent: { current },
            apply: { _ in preconditionFailure("迟到的账号资料") }
        )
        // 同一个网络错误只有当前请求可以呈现；取消不能转化成错误弹窗。
        for staleResult in [true, false] {
            current = true
            var presented = false
            do {
                try await a.loadProfile(
                    fetch: { _ -> String in
                        await Task.yield()
                        current = !staleResult
                        throw URLError(.timedOut)
                    },
                    isCurrent: { current },
                    apply: { _ in preconditionFailure() }
                )
            } catch let error as URLError where error.code == .timedOut {
                presented = true
            }
            precondition(presented == !staleResult)
        }
        left.resetSession()
        await left.waitUntilIdle()
        precondition(a.windowTitle == nil && b.windowTitle == "right")
        do {
            _ = try await a.accountTitle()
            preconditionFailure("旧模型在会话重置后仍能读取服务")
        } catch {}
        print("PASS window services and stale model rejection")

        let session = SessionUpdates<Int>()
        let other = SessionUpdates<Int>()
        var stale: (@MainActor (Int) -> Void)?
        session.refresh { stale = $0 }
        session.refresh { $0(2) }
        stale?(1)
        precondition(session.value == 2)
        session.refresh { stale = $0 }
        other.refresh { $0(3) }
        let second = ModoraManager(types: [Store.self])
        _ = try await second.openAndWait(Cart())
        let peer = SessionUpdates<Int>()
        var delayed: (@MainActor (Int) -> Void)?
        peer.refresh { delayed = $0 }
        let windows = [(session, manager), (peer, second)]
        await SessionUpdates<Int>.signOut(windows: windows, isCurrent: { false })
        precondition(manager.presentationID != nil && second.presentationID != nil)
        // 首个窗口重置会使来源任务失效，第二个窗口仍须完成注销。
        let logout = manager.currentRouter!.task {
            // 回调已排队，在注销第一次让出主执行器时执行。只检查最终值会漏掉短暂写入。
            let queued = Task { @MainActor in
                stale?(8)
                delayed?(9)
                precondition(session.value == nil && peer.value == nil)
            }
            await SessionUpdates<Int>.signOut(windows: windows, isCurrent: { true })
            await queued.value
        }
        precondition(logout != nil)
        await logout?.value
        stale?(4)
        delayed?(5)
        peer.refresh { _ in preconditionFailure("注销后禁止刷新") }
        precondition(manager.presentationID == nil && second.presentationID == nil)
        precondition(session.value == nil && peer.value == nil && other.value == 3)
        // 两次校验之间已经换号，旧模型保持关闭，但不能重置新账号的管理器。
        let replacement = ModoraManager(types: [Store.self])
        let identity = try await replacement.openAndWait(Cart())
        var checks = 0
        await SessionUpdates<Int>.signOut(windows: [(SessionUpdates<Int>(), replacement)]) {
            checks += 1
            return checks == 1
        }
        precondition(checks == 2 && replacement.presentationID == identity)
        print("PASS rejected stale logout, two-window reset and stale SDK callbacks")
    }

    @MainActor
    private static func until(_ ready: () -> Bool) async {
        let limit = ProcessInfo.processInfo.systemUptime + 5
        while !ready() {
            precondition(ProcessInfo.processInfo.systemUptime < limit, "等待业务条件超时")
            await Task.yield()
        }
    }

    @MainActor
    private static func wait(_ checkout: Checkout) async {
        await until { !checkout.phase.busy }
    }
}
