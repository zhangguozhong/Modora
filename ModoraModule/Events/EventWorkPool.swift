import ModoraCore
import Foundation

/// 系统 completion 与业务任务实际退出分开管理。取消后可立即结束系统回调，
/// 已开始的业务任务退出前，仍为它保留注入资源。绝不在命令队列内等待业务回调。
@MainActor
final class EventWorkPool {
    private var jobs: [ObjectIdentifier: [UUID: EventExecution]] = [:]
    // 每次延后销毁都有独立标识。等待链仅沿真实的消费者 -> 提供者关系传播。
    private var cleanups: [UUID: Task<Void, Never>] = [:]
    private var blockers: [ObjectIdentifier: Set<UUID>] = [:]
    func add(_ execution: EventExecution, for id: ObjectIdentifier, request: UUID) {
        jobs[id, default: [:]][request] = execution
    }

    func removeExecution(for id: ObjectIdentifier, requestID request: UUID) {
        jobs[id]?[request] = nil
        if jobs[id]?.isEmpty == true {
            jobs[id] = nil
        }
    }

    /// 调用时依赖边尚未删除。先取走旧实例的任务和等待项，再允许同类型的新实例注册。
    /// 活跃的环内成员可能仍持有当前实例，需要一起等待其处理任务，但不能相互等待销毁。
    func retire(
        _ id: ObjectIdentifier,
        graph: DependencyGraph,
        live: [ObjectIdentifier: any ApplicationModule],
        action: @escaping @MainActor () -> Void
    ) {
        // 普通页面切换没有在途工作，直接释放，避免为同步销毁创建等待集合。
        if jobs.isEmpty && blockers.isEmpty {
            action()
            return
        }
        var waits =
            blockers.removeValue(forKey: id)?.compactMap {
                cleanups[$0]
            } ?? []
        waits +=
            jobs.removeValue(forKey: id)?.values.compactMap {
                $0.task
            } ?? []
        if !jobs.isEmpty || !blockers.isEmpty {
            for consumer in graph.transitiveConsumers(of: [id]) where consumer != id {
                waits +=
                    jobs[consumer]?.values.compactMap {
                        $0.task
                    } ?? []
                waits +=
                    blockers[consumer]?.compactMap {
                        cleanups[$0]
                    } ?? []
            }
        }
        guard !waits.isEmpty else {
            action()
            return
        }
        let token = UUID()
        let providers = (graph.providers[id] ?? []).filter {
            live[$0] != nil
        }
        for provider in providers {
            blockers[provider, default: []].insert(token)
        }
        cleanups[token] = Task { [weak self] in
            for task in waits {
                await task.value
            }
            action()
            // 只移除本次标识。旧任务退出时，提供者可能已经卸载并重新创建。
            self?.cleanups[token] = nil
            for provider in providers {
                self?.blockers[provider]?.remove(token)
                if self?.blockers[provider]?.isEmpty == true {
                    self?.blockers[provider] = nil
                }
            }
        }
    }

    func waitForCleanup() async {
        while let task = cleanups.values.first {
            await task.value
        }
    }
}
