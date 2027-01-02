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
        for _ in 0..<1000 where late == nil { await Task.yield() }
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

        let selection = CitySelection()
        let request = selection.open(from: manager.currentRouter!)
        _ = try await request.value()
        let picker = manager.currentRouter!
        precondition(chooseCity("杭州", from: picker))
        selection.stopListening()
        precondition(!chooseCity("成都", from: picker) && selection.city == "杭州")
        print("PASS callback delivery and unsubscribe")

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
        await session.signOut(in: manager)
        stale?(4)
        precondition(session.value == nil && other.value == 3)
        print("PASS out-of-order SDK callbacks and session reset")
    }

    @MainActor
    private static func wait(_ checkout: Checkout) async {
        for _ in 0..<1000 where checkout.phase.busy { await Task.yield() }
        precondition(!checkout.phase.busy)
    }
}
