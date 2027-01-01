import ModoraRouter
import Foundation

public extension ModoraManager {
    /// 先验证外部来源并解析成业务路由，随后交给当前窗口审核和展示。
    /// 返回值是展示令牌。来源组必须保留，不能与内部导航共用取消权限。
    @discardableResult
    func open(_ url: URL, using resolver: DeepLinkResolver) async throws -> UUID {
        try Task.checkCancellation()
        guard acceptsInput else { throw ModoraError.injectionEnded }
        let request = NavigationRequest(
            self,
            route: try resolver.route(for: url),
            sourceGroup: resolver.group
        )
        return try await request.waitForPresentation()
    }
}
