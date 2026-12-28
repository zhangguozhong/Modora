import ModoraCore
import Foundation

@MainActor
final class EventDispatcher {
    private var handlers: [(ModuleDescriptor, any SystemEventHandling.Type)]?
    let pool = OperationTaskPool()
    var pending: [UUID: EventDelivery] = [:]

    /// 首个外部事件到达才构建能力索引，普通启动无需逐个执行协议转换。
    func targets(
        for event: SystemEvent,
        modules: [ModuleDescriptor],
        disabled: Set<ObjectIdentifier>
    ) -> [ModuleDescriptor] {
        if handlers == nil {
            handlers = modules.compactMap { item in
                guard let type = item.eventSource as? any SystemEventHandling.Type else {
                    return nil
                }
                return (item, type)
            }
        }
        let matches = (handlers ?? []).filter {
            !disabled.contains($0.0.id) && event.supports($0.1) && $0.1.accepts(event)
        }
        if event.broadcast {
            return matches.map {
                $0.0
            }
        }
        let highest = matches.map {
            $0.1.eventPriority
        }.max()
        return matches.filter {
            $0.1.eventPriority == highest
        }.map {
            $0.0
        }
    }

    /// 出队绑定后才算忙碌。每个目标只扣减一次，避免扫描所有尚未匹配的排队请求。
    private var inFlightCountByModule: [ObjectIdentifier: Int] = [:]
    func beginDelivery(to id: ObjectIdentifier) {
        inFlightCountByModule[id, default: 0] += 1
    }

    func endDelivery(to id: ObjectIdentifier) {
        guard let count = inFlightCountByModule[id] else {
            assertionFailure("重复结束事件目标")
            return
        }
        inFlightCountByModule[id] = count == 1 ? nil : count - 1
    }

    func isBusy(_ id: ObjectIdentifier) -> Bool {
        inFlightCountByModule[id] != nil
    }

    func cancel(_ id: ObjectIdentifier) {
        for value in Array(pending.values) {
            value.resolve(id, .cancelled)
        }
    }

    func cancel(generation: UUID) {
        for value in Array(pending.values) where value.generation == generation {
            value.finish(.cancelled)
        }
    }
}
