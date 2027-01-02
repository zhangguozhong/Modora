import Combine
import Modora

/// 放入调用方与提供方共享的契约模块。实际跨 Target 使用时将路由、初始化器和别名设为 public。
struct ChooseCity: CallbackRoute {
    typealias Callbacks = (String) -> Void
}

/// 调用页持有。新选择流程开始时关闭旧订阅，避免旧页面把结果发给新流程。
@MainActor
final class CitySelection: ObservableObject {
    @Published
    private(set) var city: String?
    private var subscription: NavigationRequest?

    @discardableResult
    func open(from router: ModuleRouter) -> NavigationRequest {
        stopListening()
        let request = router.open(ChooseCity()) { [weak self] city in
            self?.city = city
        }
        subscription = request
        return request
    }

    /// 编辑流程结束、主动放弃结果或切换账号时调用。不要在来源页被选择器覆盖时调用。
    /// 交付后取消只退订回调，关闭选择器由导航宿主决定。
    func stopListening() {
        subscription?.cancel()
        subscription = nil
    }
}

/// 由选择器使用自己的 router 调用。false 表示本次事件没有交给订阅者。
@MainActor
func chooseCity(_ city: String, from router: ModuleRouter) -> Bool {
    router.emit(ChooseCity.self, value: city)
}
