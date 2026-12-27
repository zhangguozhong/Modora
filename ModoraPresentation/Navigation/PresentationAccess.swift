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
