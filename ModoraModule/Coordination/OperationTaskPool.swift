import ModoraCore
import Foundation

/// 系统 completion 与业务任务实际退出分开管理。取消后可立即结束系统回调，
/// 已开始的业务任务退出前，仍为它保留注入资源。绝不在命令队列内等待业务回调。
@MainActor
final class OperationTaskPool {
    private var jobs: [ObjectIdentifier: [UUID: EventExecution]] = [:]
    // 每次延后销毁都有独立标识。等待链仅沿真实的消费者 -> 提供者关系传播。
    private var cleanups: [UUID: Task<Void, Never>] = [:]
    private var blockers: [ObjectIdentifier: Set<UUID>] = [:]
    /// 同一缓存实例的旧校验尚未退出时，拒绝再次并发校验。新实例按对象身份隔离。
    /// 首次进入失败时，下一次重试通常会创建不同实例，单看实例身份无法限制在途资源。
    private var owners: [ObjectIdentifier: Int] = [:]
    private var started: [UUID: (ObjectIdentifier, TimeInterval)] = [:]
    var outstanding: [ObjectIdentifier: [TimeInterval]] {
        let now = ProcessInfo.processInfo.systemUptime
        var result: [ObjectIdentifier: [TimeInterval]] = [:]
        for (owner, time) in started.values {
            result[owner, default: []].append(now - time)
        }
        return result
    }
    func admits(_ owner: ObjectIdentifier, limits: ModoraConfiguration.TaskLimits) -> Bool {
        started.count < limits.perWindow && owners[owner, default: 0] < limits.perModule
    }
    private var draining = Set<ObjectIdentifier>()
    func isDraining(_ instance: AnyObject) -> Bool {
        draining.contains(ObjectIdentifier(instance))
    }

    /// 已失效任务只能保留它正在使用的资源。调用者已结束逻辑事务，
    /// 此处等待实际退出，随后释放候选作用域，再允许依赖图按原顺序销毁。
    func drain(
        _ task: Task<Void, Never>,
        instance: AnyObject,
        owner: ObjectIdentifier,
        page: ResourceScope?
    ) {
        let key = ObjectIdentifier(instance)
        draining.insert(key)
        let token = UUID()
        record(token, owner: owner)
        var providers = page?.providers ?? []
        // 页面构造产生的长期依赖尚未合并进正式关系图，必须一并登记。
        if let page {
            providers.formUnion(page.moduleProviders)
        }
        providers.insert(owner)
        for provider in providers {
            blockers[provider, default: []].insert(token)
        }
        cleanups[token] = Task { @MainActor [weak self] in
            await task.value
            withExtendedLifetime(instance) {
                page?.release()
            }
            self?.complete(token)
            self?.draining.remove(key)
            self?.finish(token, providers: providers)
        }
    }

    /// 事件按请求及处理者分别登记。成功的突发事件不占用已取消任务的限额。
    private func record(_ token: UUID, owner: ObjectIdentifier) {
        owners[owner, default: 0] += 1
        started[token] = (owner, ProcessInfo.processInfo.systemUptime)
    }
    private func complete(_ token: UUID) {
        guard let (owner, _) = started.removeValue(forKey: token), let count = owners[owner] else {
            return
        }
        owners[owner] = count == 1 ? nil : count - 1
    }
    func trackCancellation(_ job: EventExecution, owner: ObjectIdentifier) {
        guard let task = job.task else {
            return
        }
        let token = UUID()
        record(token, owner: owner)
        cleanups[token] = Task { @MainActor [weak self] in
            await task.value
            self?.complete(token)
            self?.cleanups[token] = nil
        }
    }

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
            self?.finish(token, providers: Set(providers))
        }
    }

    private func finish(_ token: UUID, providers: Set<ObjectIdentifier>) {
        cleanups[token] = nil
        for provider in providers {
            blockers[provider]?.remove(token)
            if blockers[provider]?.isEmpty == true {
                blockers[provider] = nil
            }
        }
    }

    func waitForCleanup() async {
        while let task = cleanups.values.first {
            await task.value
        }
    }
}
