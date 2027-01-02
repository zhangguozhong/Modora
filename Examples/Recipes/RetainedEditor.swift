import SwiftUI

/// 由路由构造器或页面作用域创建并保留，每次访问独享一份。视图重建时复用它。
@MainActor
final class EditorDraft: ObservableObject {
    @Published
    var text = ""
}

/// acquire 向业务资源协调器申请本页使用权，失败可返回 nil。
/// 成功时返回仅释放本次申请的闭包。避免从旧窗口误关新窗口已经接手的相机。
@MainActor
struct RetainedEditor: View {
    @ObservedObject
    var draft: EditorDraft
    let acquire: @MainActor () -> (@MainActor () -> Void)?
    @Environment(\.scenePhase)
    private var phase
    @State
    private var visible = false
    @State
    private var release: (@MainActor () -> Void)?

    var body: some View {
        TextField("草稿", text: $draft.text)
            .onAppear {
                visible = true
                update(active: phase == .active)
            }
            .onDisappear {
                visible = false
                update(active: false)
            }
            .onChange(of: phase) { next in
                update(active: visible && next == .active)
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
