import ModoraCore
import SwiftUI

@SubApp
final class Notes: SubApplication, ObservableObject {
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

    func home(_ router: ModuleRouter) -> AnyView {
        detail(player?.title ?? "", router)
    }

    private func detail(_ title: String, _ router: ModuleRouter) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 10) {
                Text("收听笔记 · \(title)").font(.headline)
                VisitLabel(notes: self)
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
