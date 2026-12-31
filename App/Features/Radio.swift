import ModoraModule
import ModoraRouter
import SwiftUI

@SubApp
final class Radio: SubApplication, NowPlaying {
    static let icon = "radio"
    static var provides: [Any.Type] {
        [NowPlaying.self]
    }
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Station.self) { (radio: Radio, request, router) in
                radio.tune(request.name, router)
            }
        ]
    }

    private var savedNote: String?
    private var selected = false
    private var membership: Membership?
    private(set) var title = "清晨电台"

    func inject(_ services: InjectionContext) throws {
        membership = try services.resolve(Membership.self)
    }

    private func tune(_ name: String, _ router: ModuleRouter) -> AnyView {
        title = name
        return home(router)
    }

    func home(_ router: ModuleRouter) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                Text("会员积分 · \(membership?.points ?? 0)").font(.subheadline)
                if let savedNote { Text("最近保存 · \(savedNote)").font(.caption) }
                Button("写一条收听笔记") { [weak self] in
                    guard let title = self?.title else { return }
                    router.open(NoteDraft(title: title)) { title in
                        self?.savedNote = title
                    }
                }
            }
        )
    }

    func handle(_ event: ModuleLifecycleEvent) -> String {
        switch event {
        case .enter: selected = true
        case .exit: selected = false
        case .background where selected: return "模拟暂停"
        case .foreground where selected: return "模拟恢复"
        default: break
        }
        return ""
    }
}
