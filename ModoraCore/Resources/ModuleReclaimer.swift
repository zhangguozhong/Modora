import Foundation

extension ModoraManager {
    /// 先让模块主动释放业务缓存，再按压力策略评估实例。
    func processReclamation(_ trigger: ReclamationTrigger) {
        if trigger == .memoryPressure {
            for item in storage.creationOrder.reversed() {
                withModuleCallback(item.id) {
                    (instances[item.id] as? MemoryPressureHandling)?.didReceiveMemoryWarning()
                }
            }
        }
        reclaimUnusedModules(underMemoryPressure: trigger == .memoryPressure)
    }

    func isProtectedFromReclamation(_ item: ModuleDescriptor) -> Bool {
        item.id == activeModuleID || storage.pinned.contains(item.id)
            || item.type.retentionPolicy == .permanent
            || events.isBusy(item.id)
            || (!routeScopes.isEmpty && routeScopes.protects(item.id))
    }

    /// 运行时读取策略，允许业务在运行中调整。仅有常驻或压力回收实例时无需分配集合。
    /// 若仍有旧计时器，必须完整处理一次，确保策略切换不会残留唤醒任务。
    var needsReclamation: Bool {
        reclamationTimer.needsUpdate
            || storage.creationOrder.contains {
                switch $0.type.retentionPolicy {
                case .memoryPressure, .permanent: return false
                // 活跃路由组在同一入口切换参数时没有退出，无需为它单独遍历依赖图。
                // 保留计时器和压力路径，真正退出后仍按依赖顺序清理。
                case .afterExit: return moduleStates[$0.id] == .inactive
                case .idle, .whenUnused: return true
                }
            }
    }

    /// 先求保留集合的传递闭包，再清理候选，避免工厂环中的共享实例被提前回收。
    func reclaimUnusedModules(underMemoryPressure pressure: Bool) {
        guard pressure || needsReclamation else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let candidates = ModuleReclaimer.candidates(in: self, pressure: pressure, now: now)
        if !candidates.isEmpty {
            // 普通回收保留返回记录，内存压力下集中删除失效历史，避免逐项重复扫描。
            let order = dependencies.graph.releaseOrder(storage.creationOrder).filter {
                candidates.contains($0.id)
            }
            if pressure {
                history.removeAll {
                    candidates.contains($0.0.id)
                }
                canGoBack = !history.isEmpty
            }
            releaseBatch(order)
        }
        reclamationTimer.schedule(after: now) { [weak self] in
            self?.enqueue(.sweep(.routine))
        }
    }
}

/// 依据当前依赖与保留策略筛选候选，不执行销毁回调。避免遍历期间修改实例集合。
@MainActor
enum ModuleReclaimer {
    static func candidates(
        in manager: ModoraManager,
        pressure: Bool,
        now: TimeInterval
    ) -> Set<ObjectIdentifier> {
        var keep = Set<ObjectIdentifier>()
        if let page = manager.pageScope {
            keep.insert(page.owner.id)
        }
        var candidates = Set<ObjectIdentifier>()
        for item in manager.storage.creationOrder {
            let id = item.id
            let policy = item.type.retentionPolicy
            var release = false
            // 非闲置策略可能由业务动态切换而来，需要移除之前登记的截止点。
            switch policy {
            case .idle: break
            default: manager.reclamationTimer.forget(id)
            }
            if manager.isProtectedFromReclamation(item) {
                manager.reclamationTimer.forget(id)
            } else if pressure {
                release = true
            } else {
                switch policy {
                case .afterExit: release = manager.moduleStates[id] == .inactive
                case .whenUnused: release = true
                case .idle(let seconds):
                    release = manager.reclamationTimer.expired(id, after: seconds, now: now)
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
        let retained = manager.dependencies.graph.transitiveProviders(of: keep)
        for item in manager.storage.creationOrder where retained.contains(item.id) {
            guard case .idle = item.type.retentionPolicy,
                let users = manager.dependencies.graph.consumers[item.id],
                !users.isDisjoint(with: retained)
            else {
                continue
            }
            let upstream = manager.dependencies.graph.transitiveProviders(of: [item.id])
            if !users.intersection(retained).isSubset(of: upstream) {
                manager.reclamationTimer.forget(item.id)
            }
        }
        candidates.subtract(retained)
        return candidates
    }
}
