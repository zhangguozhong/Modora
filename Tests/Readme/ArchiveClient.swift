import Modora
import OrderContracts
import Orders
import SwiftUI

/// 消费端只能看见订单契约。不要引用 Orders 中的实现类型，否则链接器会主动抽取目标文件，
/// 使“只依赖自动注册”的测试退化成普通符号引用测试。
@main
struct ArchiveClient {
    @MainActor
    static func main() async throws {
        let manager = ModoraManager()
        let request = OrderDetailRoute(orderID: "10086")
        do {
            let receipt = try await manager.openAndWait(request)
            guard manager.presentationID == receipt, manager.currentPage is Text else {
                throw ModoraError.invalidDestination(module: Self.self, route: OrderDetailRoute.self)
            }
            print("ORDER_OPENED")
        } catch ModoraError.routeNotFound(let type) where type == OrderDetailRoute.self {
            // 仅明确的缺失路由可作为反例，编译失败、崩溃或其他业务错误必须让检查失败。
            print("ORDER_NOT_REGISTERED")
        }
    }
}
