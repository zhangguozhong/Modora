import SwiftUI
import ModoraRouter

/// 在启动参数加入 --navigation-adapter 即可使用此窗口。导航栏和路径都由应用持有。
/// 普通系统返回直接退出受管区段。受保护的草稿通过本窗口的按钮先审核再返回。
@available(iOS 16, *)
@MainActor
struct NavigationExample: View {
    enum Entry: Hashable { case visit(UUID) }
    private final class Store { var visits: [Entry] = [] }
    @StateObject
    private var modora: ModoraManager
    @StateObject
    private var adapter: SwiftUINavigationAdapter<Entry>

    init() {
        let store = Store()
        let projection = SwiftUINavigationAdapter<Entry>(
            read: { store.visits },
            write: { store.visits = $0 },
            embed: Entry.visit,
            extract: {
                switch $0 {
                case .visit(let id): return id
                }
            }
        )
        _adapter = StateObject(wrappedValue: projection)
        _modora = StateObject(wrappedValue: Self.manager(for: projection))
    }

    private static func manager(for adapter: SwiftUINavigationAdapter<Entry>) -> ModoraManager {
        var options = ModoraConfiguration(navigation: .init(timing: .whenActive))
        // 仅系统栈适配器采用跨子应用保活，业务页面继续使用原生导航。
        options.navigation.retainsSubApplications = true
        options.navigation.retention = .retained(
            maximumDepth: options.navigation.maximumHistoryCount
        )
        let modora = ModoraManager(configuration: options, navigator: adapter.session)
        adapter.attach(modora)
        return modora
    }

    var body: some View {
        Content(adapter: adapter, modora: modora)
    }
    private struct Content: View {
        @ObservedObject
        var adapter: SwiftUINavigationAdapter<Entry>
        @ObservedObject
        var modora: ModoraManager
        var body: some View {
            NavigationStack(path: adapter.binding) {
                VStack {
                    Button("打开电台") { modora.open(Station(name: "午夜爵士")) }
                    if let error = modora.lastError { Text(error.localizedDescription) }
                }
                .navigationTitle("系统导航示例")
                .navigationDestination(for: Entry.self) { entry in
                    switch entry {
                    case .visit(let id):
                        ModoraPageView(modora, id: id)
                            .navigationBarBackButtonHidden(adapter.controlled)
                            .toolbar {
                                if adapter.controlled && modora.canGoBack {
                                    Button("审核并返回") { modora.goBack() }
                                }
                            }
                    }
                }
            }
            .modoraLifecycle(modora)
        }
    }
}
