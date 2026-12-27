import Foundation

/// 每个窗口独立注入的展示端。业务仍然只调用 open、goBack 或 ModuleRouter。
///
/// 宿主在创建 ModoraManager 时注入实现，可以更新现有导航栈、标签页或弹窗状态。
/// 每个窗口应使用自己的导航器，避免一个窗口的清理通知影响另一个窗口。
/// 管理器强持有导航器。需要回调管理器或访问宿主控制器时，请使用弱引用。
@MainActor
public protocol ModuleNavigator: AnyObject {
    /// 当前命令完成后同步调用。此时可读取最新的页面和返回状态。
    /// 同一条命令最多通知一次。跨模块切换只交付最终结果，原页保留的失败请求不会触发回调。
    /// 在这里发起的新导航会进入管理器队列，不能同步阻塞等待下一次导航。
    ///
    /// - Parameter change: 本次逻辑导航的结果。转场动画由宿主安排，管理器不会等待动画结束。
    func navigate(_ change: ModuleNavigation)
}

/// 描述一次已提交的变化。返回时由业务重新构造页面，不应直接复用旧控制器。
/// 只保存当前展示所需的内容，长期缓存变化记录会延长页面及其依赖的生命周期。
public enum ModuleNavigation {
    /// 打开首页、访问路由或重复访问同一入口。是否压栈由宿主决定。
    case open(ModulePresentation)
    /// 管理器已消费一条返回历史，携带重新构造的目标页面。
    /// 宿主应把新页面同步到对应的栈位置。此处再次调用 goBack() 会请求再返回一层。
    case back(ModulePresentation)
    /// 活动入口被卸载、销毁、重置或断开。标识用于防止异步清理误删新页面。
    /// previousID 对应上次交付的 token。异步转场结束时，先比较宿主仍在展示的令牌，
    /// 再移除对应视图；此时管理器的 presentationID 可能已经为空或指向下一页。
    case clear(previousID: UUID)

    /// 只关心最终展示内容的宿主可以直接使用此属性，无需区分导航方向。
    /// 只有 clear 返回 nil。若快照存在但 page 为空，表示入口有效且没有返回可展示的内容。
    public var presentation: ModulePresentation? {
        switch self {
        case .open(let value), .back(let value):
            return value
        case .clear:
            return nil
        }
    }
}

/// 单次展示的只读快照。核心层不依赖具体 UI 框架，页面保持业务返回的原始类型。
public struct ModulePresentation {
    /// 模块的类型身份。同一模块可以对应多个不同的展示令牌。
    public let id: ModuleDescriptor.ID
    /// 直接打开模块首页时为空。通过路由访问时保留原请求，宿主可按请求类型选择展示方式。
    public let route: (any ModuleRoute)?
    /// 与管理器的 presentationID 一致，重复打开同一个路由仍会生成新值。
    public let token: UUID
    /// 无界面子应用返回 Void 时为 nil，仍属于一次有效访问。
    /// 在 UI 适配层按需转换为 View 或 UIViewController。纯 Swift 宿主也可以从这里读取业务数据。
    public let page: Any?
    // 进入回调可能同步请求登出或换窗。用创建事务的代次判断页面是否仍可展示。
    let generation: UUID
}

extension ModoraManager {
    /// 跨模块切换先退出再进入，只交付最后的有效页面。管理器只记录已经交付的令牌，
    /// 不额外保留页面。若进入回调使新页面失效，清理的是宿主实际看到的上一页。
    func notifyNavigator(after command: ModuleCommand) {
        // 消费当前命令的标记。导航器回调提交的新请求会在下一条命令中独立处理。
        needsNavigationUpdate = false
        guard let navigator else {
            return
        }
        if let presentation, presentation.generation == contextGeneration {
            // 先记下交付令牌。即使宿主在 navigate 中立即请求卸载，也能准确清理本次展示。
            deliveredPresentationID = presentation.token
            if case .back = command {
                navigator.navigate(.back(presentation))
            } else {
                navigator.navigate(.open(presentation))
            }
        } else if let previousID = deliveredPresentationID {
            // 先清除记录再通知。后续排队的 reset 或 disconnect 不会重复清理同一页。
            deliveredPresentationID = nil
            navigator.navigate(.clear(previousID: previousID))
        }
    }
}
