import Combine
import Foundation
import ModoraCore

extension ModoraManager {
    /// 纯 Swift 返回数据，UIKit 返回控制器，SwiftUI 返回视图。无页面的业务返回 nil。
    public var currentPage: Any? {
        presentation?.page
    }

    /// 当前页面可用的路由器。不要用全局单例跨窗口保存。
    public var currentRouter: ModuleRouter? {
        presentation?.router
    }

    /// 同一模块多次访问也产生新标识，防止 SwiftUI 复用旧页面状态。
    public var presentationID: UUID? {
        presentation?.token
    }

    /// UIKit 通过发布的值同步子控制器，不依赖 SwiftUI 的重绘周期。
    /// 订阅后会立即收到当前值。跨模块时可能依次收到 nil 和新页面，闭包应直接使用收到的值。
    /// 若宿主只需要最终结果或需要区分打开与返回，请使用 ModuleNavigator。
    public var pageChanges: AnyPublisher<Any?, Never> {
        $presentation.map {
            $0?.page
        }.eraseToAnyPublisher()
    }

    /// 提交一次逻辑返回请求。无历史或当前禁止导航时忽略请求。
    /// 原生返回手势由宿主桥接，只有确认返回后才应提交，避免取消手势时误消费历史。
    public func goBack() {
        enqueue(.back)
    }

}

public extension ModoraManager {
    /// 返回指定访问，目标消失后不会改退到同类型的其他页面。所有审批均使用原窗口的调度器。
    func popTo(_ token: UUID) {
        guard token != presentationID, history.entries.contains(where: { $0.token == token }) else {
            return
        }
        scheduler.retainedBack(self, token)
    }
    /// 根页面指当前历史仍持有的最早一次访问。
    func popToRoot() {
        if let target = history.entries.first?.token { popTo(target) }
    }
    /// 替换栈顶。构建或鉴权失败时原页面与订阅保持不变。
    func replace(_ route: any ModuleRoute) { scheduler.replace(route, in: self) }
    /// 供导航适配器对齐系统栈。仅提供当前入口内的存活页面，不把历史请求伪装成可复用页面。
    var retainedPresentations: [ModulePresentation] { retainedEntries.map(\.view) }
    /// 整段退出还会移除根访问，不能复用仅检查到上一层的原生返回许可。
    package var allowsNativeExit: Bool {
        presentationID != nil && navigationReceipt != nil && !navigationHostClosed
            && !requiresControlledBoundary
    }
    /// 必须在开始原生转场之前捕获。页面恢复后旧回执不可重复使用。
    var navigationReceipt: UUID? {
        presentation?.generation != contextGeneration || pendingNative != nil ? nil : activation
    }
    /// 交互取消时不要调用。只接受当前窗口本次展示的回执。
    func confirmNavigationDismissal(_ receipt: UUID, returningTo targetID: UUID? = nil) {
        guard receipt == activation else { return }
        confirmPhysicalPop(receipt, target: targetID ?? history.entries.last?.token)
    }
}

/// 一个原生栈段的只读快照。仅保存访问令牌，不保留管理器、控制器、服务或路由参数。
/// UIKit 宿主可在 didShow 转发最终目标，SwiftUI 宿主可在类型化路径缩短时转发新末项。
/// 使用独立受管区段，宿主前缀由原导航器维护。未知目标或手势取消不能作为返回处理。
public struct NavigationPathSnapshot: Equatable, Sendable {
    public let ids: [UUID]
    public let receipt: UUID?
    /// 禁止向原生栈暴露历史时，仅保留当前访问。内层页面由框架主动返回。
    @MainActor
    @discardableResult
    public func confirmReturn(to target: UUID, in manager: ModoraManager) -> Bool {
        guard ids == manager.navigationPathSnapshot.ids, let receipt,
            manager.navigationReceipt == receipt, let current = ids.last,
            current == manager.presentationID, current != target, ids.contains(target)
        else { return false }
        manager.confirmNavigationDismissal(receipt, returningTo: target)
        return manager.navigationReceipt != receipt
    }
}

public extension ModoraManager {
    /// 原生导航只展示同一入口的保留访问。待审时不提供任何可复用凭据。
    var navigationPathSnapshot: NavigationPathSnapshot {
        guard let current = presentationID, let receipt = navigationReceipt else {
            return NavigationPathSnapshot(ids: [], receipt: nil)
        }
        let historyIDs = allowsNativeBack ? retainedPresentations.map(\.token) : []
        return NavigationPathSnapshot(ids: historyIDs + [current], receipt: receipt)
    }
}
