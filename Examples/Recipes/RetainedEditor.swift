import SwiftUI

/// 由路由构造器或页面作用域创建并保留，每次访问独享一份。视图重建时复用它。
@MainActor
final class EditorDraft: ObservableObject {
    /// 对应一次独立访问。宿主给编辑器加 .id(draft.visitID)，换账号时创建新草稿。
    /// SwiftUI 在相同位置替换模型时也会重建状态，避免新页面继续持有上次的释放闭包。
    let visitID = UUID()

    @Published
    var text = ""
}

/// acquire 向业务资源协调器申请本页使用权，失败可返回 nil。
/// 成功时返回仅释放本次申请的闭包。避免从旧窗口误关新窗口已经接手的相机。
@MainActor
struct RetainedEditor: View {
    @ObservedObject
    var draft: EditorDraft
    /// 由宿主传入，处理不会使底层视图消失的 Sheet 和业务遮罩。
    var obscured = false
    /// 由资源协调器通知或由重试按钮更新。始终用同一个值渲染，避免每次刷新都重试。
    var retryID: UUID?
    let acquire: @MainActor () -> (@MainActor () -> Void)?
    @Environment(\.scenePhase)
    private var phase
    @State
    private var visible = false
    @State
    private var release: (@MainActor () -> Void)?

    private var canAcquire: Bool {
        visible && !obscured && phase == .active
    }

    var body: some View {
        TextField("草稿", text: $draft.text)
            .onAppear {
                visible = true
                update(active: canAcquire)
            }
            .onDisappear {
                visible = false
                update(active: false)
            }
            .onChange(of: phase == .active && !obscured) { active in
                update(active: visible && active)
            }
            .onChange(of: retryID) { _ in
                if canAcquire { update(active: true) }
            }
    }

    private func update(active: Bool) {
        if active {
            guard release == nil else { return }
            release = acquire()
        } else {
            let stop = release
            release = nil
            stop?()
        }
    }
}
