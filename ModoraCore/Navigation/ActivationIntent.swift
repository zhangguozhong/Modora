import Foundation

/// 用互斥意图表达合法组合。只有展示页面需要路由和历史操作。
/// 显式启动和策略预热都保护实例，系统事件按需唤醒的实例仍遵守自己的回收策略。
package enum ActivationIntent {
    package enum Navigation {
        case push, pop
    }
    case present(route: (any ModuleRoute)?, navigation: Navigation)
    case start
    case prewarm
    case handleEvent(UUID)

    package var preparingEventID: UUID? {
        if case .handleEvent(let id) = self {
            return id
        }
        return nil
    }
}
