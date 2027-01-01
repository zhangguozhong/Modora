import ModoraCore
import Foundation

/// 只记录展示凭据，不保留页面、路由参数或业务依赖。可直接用于普通 Swift 测试与 Preview。
@MainActor
public final class NavigationRecorder: ModuleNavigator {
    /// 返回只记录已恢复的身份，不保存源页面。
    public private(set) var returned: [UUID] = []
    public private(set) var tokens: [UUID] = []
    public private(set) var cleared: [UUID] = []
    public init() {}
    public func navigate(_ change: ModuleNavigation) {
        switch change {
        case .open(let page): tokens.append(page.token)
        case .back(let page):
            tokens.append(page.token)
            returned.append(page.token)
        case .clear(let token): cleared.append(token)
        }
    }
}
