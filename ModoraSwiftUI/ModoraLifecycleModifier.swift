import SwiftUI
#if !MODORA_COCOAPODS
import ModoraCore
#endif

/// 生命周期跟随窗口根视图的持久存储。根视图释放后回主执行器清理任务和模块。
/// 异步清理时核对场景标识，避免旧窗口迟到的回调销毁已经重新绑定的管理器。
private final class WindowLifetime: ObservableObject {
    let scene = SceneContext()
    var owner: ModoraManager?
    deinit {
        guard let owner else {
            return
        }
        let expected = scene
        Task { @MainActor in
            // 先请求中断，避免正在准备的业务反过来等待窗口销毁。
            owner.disconnect(ifCurrent: expected)
            await owner.waitUntilIdle()
        }
    }
}

/// 挂在 WindowGroup 的稳定根视图。每个窗口独立读取 scenePhase，避免使用 App 层的聚合状态。
/// 页面临时消失不等于系统断开会话，所以不在 onDisappear 中销毁业务数据。
@MainActor
private struct ModoraLifecycleModifier: ViewModifier {
    let modora: ModoraManager
    @Environment(\.scenePhase)
    private var phase
    @StateObject
    private var lifetime = WindowLifetime()
    func body(content: Content) -> some View {
        content.onAppear {
            lifetime.owner = modora
            modora.connect(lifetime.scene)
            update(phase)
        }.onChange(of: phase) {
            update($0)
        }
        .onOpenURL {
            modora.send(.url($0))
        }
    }

    private func update(_ phase: ScenePhase) {
        switch phase {
        case .active: modora.transition(to: .foregroundActive)
        case .inactive: modora.transition(to: .foregroundInactive)
        case .background: modora.transition(to: .background)
        @unknown default: break
        }
    }
}

public extension View {
    @MainActor
    func modoraLifecycle(_ modora: ModoraManager) -> some View {
        modifier(ModoraLifecycleModifier(modora: modora))
    }
}
