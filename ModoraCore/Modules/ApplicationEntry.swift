/// 有导航入口的业务单元。首页可返回 SwiftUI 视图、UIKit 控制器或普通 Swift 数据。
/// 由宿主选择如何展示结果，核心层不导入 SwiftUI，也不假设页面类型。
@MainActor
public protocol ApplicationEntry: ApplicationModule, SubApplicationLifecycle {
    associatedtype Home = Void
    /// 宏生成的路由和手动 destinations 分开收集，重复项交给同一索引检查。
    static var modoraRoutes: [ModuleDestination] {
        get
    }
    static var icon: String {
        get
    }
    static var destinations: [ModuleDestination] {
        get
    }

    func home(_ router: ModuleRouter) -> Home
}
