import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ModoraRouter
// 不能嵌套另一个观察全局当前页的宿主，旧节点收到通知时可能把新页面挂到旧位置。
/// 已有 NavigationStack 可在 navigationDestination 里按访问标识渲染。
@MainActor
public struct ModoraPageView: View {
    @ObservedObject
    private var manager: ModoraManager
    private let id: UUID
    public init(_ manager: ModoraManager, id: UUID) {
        self.manager = manager
        self.id = id
    }
    @ViewBuilder
    public var body: some View {
        if manager.presentationID == id, manager.navigationReceipt != nil {
            Group {
                if let page = manager.currentPage as? any View {
                    AnyView(page)
                } else {
                    #if canImport(UIKit)
                    if let vc = manager.currentPage as? UIViewController {
                        ModuleControllerView { vc }
                    }
                    #endif
                }
            }.environment(\.modoraRouter, manager.currentRouter).id(id)
        }
    }

}
