import ModoraModule
import ModoraRouter
import SwiftUI

@SubApp
final class Notes: SubApplication, SubApplicationEntryValidating, ObservableObject {
    static let icon = "note.text"
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(NoteDraft.self) { (notes: Notes, draft, router) in
                notes.detail(draft.title, router)
            }
        ]
    }

    private struct VisitLabel: View {
        @ObservedObject
        var notes: Notes
        var body: some View {
            Text("第 \(notes.visits) 次打开").font(.caption)
        }
    }

    @Published
    private var visits = 0
    private var player: NowPlaying?

    func inject(_ services: InjectionContext) throws {
        player = try services.resolve(NowPlaying.self)
    }

    /// 跨应用打开或返回时先确认音频来源已经注入。拒绝时原页面保持可用，
    /// 正式的访问计数仍在 enter 事件中更新，同一子应用内换页不会重复校验。
    func validateEntry() async throws {
        try Task.checkCancellation()
        guard player != nil else {
            throw ModoraError.missingService(module: Self.self, service: NowPlaying.self)
        }
    }

    func home(_ router: ModuleRouter) -> AnyView {
        detail(player?.title ?? "", router)
    }

    private func detail(_ title: String, _ router: ModuleRouter) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 10) {
                Text("收听笔记 · \(title)").font(.headline)
                VisitLabel(notes: self)
                Button("保存并返回") {
                    // 直接打开或从历史返回时没有订阅，此时仍可以正常返回电台。
                    router.emit(NoteDraft.self, value: title)
                    router.open(Station(name: title))
                }
                Button("返回电台") {
                    router.open(Station(name: title))
                }
            }
        )
    }

    func handle(_ event: ModuleLifecycleEvent) -> String {
        guard event == .enter else {
            return ""
        }
        visits += 1
        return "第 \(visits) 次打开"
    }
}
