import SwiftUI
import ModoraCore
import ModoraRouter

private struct ModoraRouterKey: EnvironmentKey {
    static let defaultValue: ModuleRouter? = nil
}

public extension EnvironmentValues {
    /// 当前页面的子视图可用 @Environment(\.modoraRouter) 获取。未挂载时为空。
    var modoraRouter: ModuleRouter? {
        get {
            self[ModoraRouterKey.self]
        }
        set {
            self[ModoraRouterKey.self] = newValue
        }
    }
}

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
        }
        .environment(\.modoraRouter, modora.currentRouter)
        .id(modora.presentationID)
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

extension SwiftUI.AnyView: ModoraRouter.RouteScopeRetaining {}

/// AnyView 的副本共享视图树中的租约。组件不必先挂载到窗口才能持有服务，
/// 移出视图树后，调用方仍保留的副本也可以继续使用。独立路由器覆盖外层页面的环境值。
extension AnyView {
    @MainActor
    public func retainingRouteScope(_ lifetime: AnyObject, router: ModuleRouter) -> AnyView {
        AnyView(
            ScopedRouteView(content: self, lifetime: lifetime)
                .environment(\.modoraRouter, router)
        )
    }
}

private struct ScopedRouteView: View {
    let content: AnyView
    let lifetime: AnyObject
    var body: some View {
        content
    }
}

public extension RouteContext {
    /// 闭包内创建具体视图，完成自动绑定后再擦除类型，保留路由事务的回滚语义。
    func view<Content: View>(_ build: () throws -> Content) throws -> AnyView {
        AnyView(try make(build))
    }

    /// 在构造上下文内创建具体 View，再做类型擦除。不要传入其他窗口已经构造的值。
    func view<Content: View>(_ content: Content) throws -> AnyView {
        if let target = content as? any ServiceInjectable {
            _ = try bind(target)
        }
        return AnyView(content)
    }
}
