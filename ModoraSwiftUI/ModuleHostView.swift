import SwiftUI
#if !MODORA_COCOAPODS
import ModoraCore
#endif

/// 在 SwiftUI 视图中观察当前页面。宿主负责持有容器、转发生命周期及处理空页面。
public struct ModuleHostView: View {
    @ObservedObject
    private var modora: ModoraManager
    /// 观察宿主传入的管理器。建议在窗口根视图用 StateObject 持有它，避免重绘时重新创建。
    public init(_ modora: ModoraManager) {
        self.modora = modora
    }
    public var body: some View {
        // 使用单次展示的令牌区分页面。同一路由再次打开时，SwiftUI 会为新访问建立独立状态。
        Group {
            if let view = modora.currentPage as? any View {
                AnyView(view)
            } else {
                nativePage
            }
        }.id(modora.presentationID)
    }

    /// 在支持 UIKit 的平台桥接原生控制器。无法展示的业务数据留给宿主读取。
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
