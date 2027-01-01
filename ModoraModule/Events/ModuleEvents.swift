import Foundation
import ModoraCore

extension EventDelivery: ScheduledEvent {
    func execute(in manager: ModoraManager) async {
        await manager.deliver(self)
    }
}

extension EventDispatcher: EventState {
    var outstandingTasks: [ObjectIdentifier: [TimeInterval]] {
        pool.outstanding
    }
    func checkDeadline(_ id: UUID) -> Bool {
        pending[id]?.checkDeadline() == true
    }
}

extension ModoraManager {
    /// 按窗口惰性分配。纯服务和路由不会因为 reset 或断开场景而构造事件池和计时器。
    var events: EventDispatcher {
        if let existing = eventState as? EventDispatcher {
            return existing
        }
        let dispatcher = EventDispatcher()
        eventState = dispatcher
        return dispatcher
    }
    var reclamationTimer: IdleReclamationTimer {
        if let timer = moduleWindowState.timer {
            return timer
        }
        let timer = IdleReclamationTimer()
        moduleWindowState.timer = timer
        return timer
    }
}
