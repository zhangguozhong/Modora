import ModoraModule
import ModoraRouter
import SwiftUI

/// 登录状态由宿主持有。界面只模拟用户确认，不接收或保存真实凭据。
@MainActor
private final class ExampleAccess: ObservableObject, RouteInterceptor {
    let requirement = RouteRequirement("login")
    @Published
    private(set) var waiting = false
    private(set) var attempts = 0
    private var authenticated = false
    private var reply: AsyncStream<Bool>.Continuation?

    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        guard context.route is NoteDraft, !authenticated else { return .allow }
        return .suspend(requirement)
    }

    /// 使用可取消的异步序列等待按钮。最后一个请求撤销后，等待也会结束。
    func login() async throws -> Bool {
        attempts += 1
        let responses = AsyncStream<Bool> { reply = $0 }
        waiting = true
        defer {
            waiting = false
            reply?.finish()
            reply = nil
        }
        for await approved in responses {
            try Task.checkCancellation()
            if approved { authenticated = true }
            return approved
        }
        throw CancellationError()
    }

    func finish(_ granted: Bool) {
        reply?.yield(granted)
        reply?.finish()
    }
}

/// 示例独享管理器，退出后不会更改主窗口的登录状态或导航历史。
struct SharedLoginExample: View {
    @Environment(\.scenePhase)
    private var phase
    @Environment(\.dismiss)
    private var dismiss
    @StateObject
    private var manager = ModoraManager()
    @StateObject
    private var access = ExampleAccess()
    @State
    private var summary: String?
    var body: some View {
        NavigationView {
            List {
                Section("两次导航，共享一次登录") {
                    Text("两个笔记请求已提交。登录成功后，每个请求都会重新检查权限。")
                    if access.waiting {
                        Button("模拟登录成功") { access.finish(true) }
                        Button("拒绝登录", role: .cancel) { access.finish(false) }
                    } else if let summary {
                        Text(summary)
                    } else {
                        ProgressView()
                    }
                }
            }
            .navigationTitle("共享登录")
            .toolbar { Button("关闭") { dismiss() } }
        }
        .navigationViewStyle(.stack)
        .task { await run() }
        .onChange(of: phase) { state in updateWindow(state) }
        .onDisappear {
            manager.disconnect()
            manager.setRouteInterceptors([])
            manager.destroyAllInstances()
        }
    }

    @MainActor
    private func updateWindow(_ state: ScenePhase) {
        switch state {
        case .active: manager.transition(to: .foregroundActive)
        case .background: manager.transition(to: .background)
        default: manager.transition(to: .foregroundInactive)
        }
    }

    @MainActor
    private func run() async {
        manager.connect(SceneContext())
        updateWindow(phase)
        var options = RouteReviewOptions()
        #if DEBUG
        // 同一登录组可能服务多个独立请求。审核按请求编号关联，不能拿分组编号代替。
        options.observe = { event in print("review", event.id, event.state) }
        manager.onRequestEvent = { event in
            print("request", event.id, event.operationID?.uuidString ?? "—", event.succeeded)
        }
        #endif
        options.order = .submissionOrder
        options.requirementRecovery = .waitUntilActive
        options.coordinate(access.requirement) { [access] in try await access.login() }
        manager.setRouteInterceptors([access], options: options)
        let requests = ["第一份笔记", "第二份笔记"].map { manager.submit(NoteDraft(title: $0)) }
        var succeeded = 0
        for request in requests {
            if (try? await request.value()) != nil { succeeded += 1 }
        }
        guard !Task.isCancelled else { return }
        summary = "登录 \(access.attempts) 次，成功 \(succeeded) 项"
    }
}
