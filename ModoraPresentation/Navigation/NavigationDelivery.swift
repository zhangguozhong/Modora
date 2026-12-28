import ModoraCore
import Foundation

extension ModoraManager {
    /// 跨模块切换先退出再进入，只交付最后的有效页面。管理器只记录已经交付的令牌，
    /// 不额外保留页面。若进入回调使新页面失效，清理的是宿主实际看到的上一页。
    package func notifyNavigator(after command: OperationCommand) {
        // 消费当前命令的标记。导航器回调提交的新请求会在下一条命令中独立处理。
        needsNavigationUpdate = false
        guard let navigator else {
            return
        }
        if let presentation, presentation.generation == contextGeneration {
            // 原生返回后恢复的历史页也属于回退，避免宿主再次把它压入导航栈。
            switch command {
            case .back, .dismiss:
                deferredBack = true
            default:
                break
            }
            // didEnter 允许同步切到后台。仅保留交付标记，恢复时重新校验页面代次。
            guard canNavigate else {
                needsNavigationUpdate = true
                return
            }
            // 先记下交付令牌。即使宿主在 navigate 中立即请求卸载，也能准确清理本次展示。
            deliveredPresentationID = presentation.token
            if deferredBack {
                deferredBack = false
                navigator.navigate(.back(presentation))
            } else {
                navigator.navigate(.open(presentation))
            }
        } else if let previousID = deliveredPresentationID {
            // 先清除记录再通知。后续排队的 reset 或 disconnect 不会重复清理同一页。
            deferredBack = false
            deliveredPresentationID = nil
            navigator.navigate(.clear(previousID: previousID))
        }
    }
}
