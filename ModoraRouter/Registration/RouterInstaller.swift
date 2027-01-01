import ModoraCore
import ModoraPresentation

/// 入口由独立路由记录或子应用的首个目的地提供。只使用 resolve / perform 也会产生
/// 指向 Router 和 Presentation 协议见证表的链接引用，避免依赖其他页面恰好调用 open。
@MainActor
enum RouterInstaller {
    static func install(_ store: CapabilityStore) {
        guard store.routing == nil else {
            return
        }
        store.routing = {
            $0
        }
        store.presentation = {
            $0
        }
        store.makeIndex = {
            RouteCatalog()
        }
    }
}
