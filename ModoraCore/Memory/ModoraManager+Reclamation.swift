import Foundation

extension ModoraManager {
    /// 先让模块主动释放业务缓存，再按压力策略评估实例。
    func processReclamation(_ trigger: ReclamationTrigger) {
        if trigger == .memoryPressure {
            for item in liveModulesInCreationOrder.reversed() {
                (instances[item.id] as? MemoryPressureHandling)?.didReceiveMemoryWarning()
            }
        }
        reclaimUnusedModules(underMemoryPressure: trigger == .memoryPressure)
    }

    func isProtectedFromReclamation(_ item: ModuleDescriptor) -> Bool {
        item.id == activeModuleID || pinnedModuleIDs.contains(item.id)
            || item.type.retentionPolicy == .permanent
            || events.isBusy(item.id)
    }

    /// 运行时读取策略，允许业务在运行中调整。仅有常驻或压力回收实例时无需分配集合。
    /// 若仍有旧计时器，必须完整处理一次，确保策略切换不会残留唤醒任务。
    var needsReclamation: Bool {
        idleClock.needsUpdate
            || liveModulesInCreationOrder.contains {
                switch $0.type.retentionPolicy {
                case .memoryPressure, .permanent: return false
                case .idle, .afterExit, .whenUnused: return true
                }
            }
    }

    /// 先求保留集合的传递闭包，再清理候选，避免工厂环中的共享实例被提前回收。
    func reclaimUnusedModules(underMemoryPressure pressure: Bool) {
        guard pressure || needsReclamation else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        var keep = Set<ObjectIdentifier>()
        var candidates = Set<ObjectIdentifier>()
        for item in liveModulesInCreationOrder {
            let id = item.id
            let policy = item.type.retentionPolicy
            var release = false
            // 非闲置策略可能由业务动态切换而来，需要移除之前登记的截止点。
            switch policy {
            case .idle: break
            default: idleClock.forget(id)
            }
            if isProtectedFromReclamation(item) {
                idleClock.forget(id)
            } else if pressure {
                release = true
            } else {
                switch policy {
                case .afterExit: release = moduleStates[id] == .inactive
                case .whenUnused: release = true
                case .idle(let seconds): release = idleClock.expired(id, after: seconds, now: now)
                case .permanent, .memoryPressure: break
                }
            }
            if release {
                candidates.insert(id)
            } else {
                keep.insert(id)
            }
        }
        // 独立的闲置环必须能够整体到期。只有环外保留的使用者才能重置闲置时间。
        let retained = graph.transitiveProviders(of: keep)
        for item in liveModulesInCreationOrder where retained.contains(item.id) {
            guard case .idle = item.type.retentionPolicy, let users = graph.consumers[item.id],
                !users.isDisjoint(with: retained)
            else {
                continue
            }
            let upstream = graph.transitiveProviders(of: [item.id])
            if !users.intersection(retained).isSubset(of: upstream) {
                idleClock.forget(item.id)
            }
        }
        candidates.subtract(retained)
        if !candidates.isEmpty {
            for item in graph.releaseOrder(liveModulesInCreationOrder)
            where candidates.contains(item.id) {
                releaseModuleInstance(item, preservingHistory: !pressure)
            }
        }
        idleClock.schedule(after: now) { [weak self] in
            self?.enqueue(.sweep(.routine))
        }
    }
}
