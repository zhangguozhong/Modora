import Foundation

/// 单次展示的只读快照。核心层不依赖具体 UI 框架，页面保持业务返回的原始类型。
public struct ModulePresentation {
    package init(
        id: ModuleDescriptor.ID,
        route: (any ModuleRoute)?,
        token: UUID,
        page: Any?,
        router: ModuleRouter,
        generation: UUID,
        navigationPolicy: NavigationPolicy
    ) {
        self.navigationPolicy = navigationPolicy
        self.id = id
        self.route = route
        self.token = token
        self.page = page
        self.router = router
        self.generation = generation
    }

    /// 模块的类型身份。同一模块可以对应多个不同的展示令牌。
    public let id: ModuleDescriptor.ID
    /// 直接打开模块首页时为空。通过路由访问时保留原请求，宿主可按请求类型选择展示方式。
    public let route: (any ModuleRoute)?
    /// 与管理器的 presentationID 一致，重复打开同一个路由仍会生成新值。
    public let navigationPolicy: NavigationPolicy
    /// 本次访问令牌，重新激活时仍保持不变。
    public let token: UUID
    /// 无界面子应用返回 Void 时为 nil，仍属于一次有效访问。
    /// 在 UI 适配层按需转换为 View 或 UIViewController。纯 Swift 宿主也可以从这里读取业务数据。
    public let page: Any?
    /// 限定到本次展示的路由器。宿主可传给子视图，旧页面的跳转在换页后自动失效。
    public let router: ModuleRouter
    // 进入回调可能同步请求登出或换窗。用创建事务的代次判断页面是否仍可展示。
    package let generation: UUID
}
