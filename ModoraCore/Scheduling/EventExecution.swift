import Foundation

/// 事件处理者及其继承任务共享写入许可。系统完成、超时或卸载后撤销许可，
/// 即使业务忽略取消请求也不能通过原处理任务向管理器写入新的导航命令。
@MainActor
package final class EventExecution {
    package init() {}
    @TaskLocal
    package static var current: EventExecution?
    package private(set) var valid = true
    package var task: Task<Void, Never>?
    // 单个事件可能并发等待多个懒依赖。撤销权限时先摘除监听器，再通知等待者。
    package var cancellationObservers: [UUID: () -> Void] = [:]
    package func revoke(cancel: Bool) {
        valid = false
        let observers = cancellationObservers
        cancellationObservers.removeAll()
        for callback in observers.values {
            callback()
        }
        if cancel {
            task?.cancel()
        }
    }
}
