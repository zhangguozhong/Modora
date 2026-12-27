import SwiftUI
#if !MODORA_COCOAPODS
import ModoraCore
#endif

/// 在 SwiftUI 视图中观察当前页面。宿主负责持有容器、转发生命周期及处理空页面。
public struct ModuleHostView: View {
    @ObservedObject
    private var modora: ModoraManager
    public init(_ modora: ModoraManager) {
        self.modora = modora
    }
    public var body: some View {
        Group {
            if let view = modora.currentPage as? any View {
                AnyView(view)
            } else {
                nativePage
            }
        }.id(modora.presentationID)
    }

    @ViewBuilder
    private var nativePage: some View {
        #if canImport(UIKit)
        if let controller = modora.currentPage as? UIViewController {
            ModuleControllerView {
                controller
            }
        }
        #else
        EmptyView()
        #endif
    }
}

#if canImport(UIKit)
import UIKit

public extension ModoraManager {
    /// 把页面容器嵌入 UIKit 导航栈，页面切换时复用同一个宿主控制器。
    func makeViewController() -> UIViewController {
        UIHostingController(rootView: ModuleHostView(self))
    }
}

#endif
