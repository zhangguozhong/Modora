import Foundation
import Combine
import Modora

/// 放入调用方与提供方共享的契约模块。实际跨 Target 使用时将路由、初始化器和别名设为 public。
struct ChooseCity: CallbackRoute {
    /// 宿主从路由取出本次标识并随页面保存，关闭时不能再读取模型中的最新标识。
    let id = UUID()
    typealias Callbacks = (String) -> Void
}

/// 宿主在一次地址编辑期间持有。重建来源页时继续使用相同的选择模型。
@MainActor
final class AddressEditFlow {
    let selection = CitySelection()
}

/// 只保存选择结果和订阅，不持有页面。
@MainActor
final class CitySelection: ObservableObject {
    @Published
    private(set) var city: String?
    private var subscription: (id: UUID, request: NavigationRequest)?
    var selectionID: UUID? { subscription?.id }

    var isSelecting: Bool { subscription != nil }

    /// true 表示已展示。重复点击直接忽略，不能先取消正在使用的订阅。
    @discardableResult
    func open(from router: ModuleRouter) async throws -> Bool {
        guard !isSelecting else { return false }
        // 闭包保留小型结果模型，不捕获 VC。收到第一条结果立即退订。
        let route = ChooseCity()
        let request = router.open(route) { [self] city in
            guard selectionID == route.id else { return }
            stopListening(for: route.id)
            self.city = city
        }
        subscription = (route.id, request)
        do {
            _ = try await request.value()
            return true
        } catch {
            // 旧请求失败时用户可能已经重试，不能清掉新订阅。
            stopListening(for: route.id)
            throw error
        }
    }

    /// 选择器确认关闭或放弃编辑时调用。来源页被覆盖时继续监听。
    /// 交互返回取消时不调用。上一轮关闭通知即使晚于下一轮打开，也不能撤销新订阅。
    func stopListening(for id: UUID) {
        guard let previous = subscription, previous.id == id else { return }
        subscription = nil
        previous.request.cancel()
    }

    /// 切换账号清除旧值，普通取消保留上一次选择。
    func reset() {
        if let selectionID { stopListening(for: selectionID) }
        city = nil
    }
}

/// 由选择器使用自己的 router 调用。false 表示本次事件没有交给订阅者。
@MainActor
func chooseCity(_ city: String, from router: ModuleRouter) -> Bool {
    router.emit(ChooseCity.self, value: city)
}
