import Foundation

extension ModoraManager {
    /// 主动销毁不禁用注册入口。仍被其他实例使用时必须保留提供者。
    func destroyIfUnused(_ item: ModuleDescriptor) {
        if let user = liveModulesInCreationOrder.first(where: {
            graph.providers[$0.id]?.contains(item.id) == true
        }) {
            reportError(.destructionRejected(module: item.type, consumer: user.type))
        } else {
            lastError = nil
            releaseModuleInstance(item)
        }
    }

    // 先退出页面、清理资源并发出销毁事件，再移除实例引用。保留历史时，返回操作会重新构造页面。
    func releaseModuleInstance(_ item: ModuleDescriptor, preservingHistory: Bool = false) {
        guard let instance = instances[item.id] else {
            return
        }
        if activeModuleID == item.id {
            exitModule(item)
            history.removeAll()
        } else if !preservingHistory {
            history.removeAll {
                $0.0.id == item.id
            }
        }
        canGoBack = !history.isEmpty
        events.cancel(item.id)
        moduleStates[item.id] = .destroying
        let actions = cleanupActionsByModule.removeValue(forKey: item.id)
        let resources = serviceContainer.modules[item.id]
        events.pool.retire(item.id, graph: graph, live: instances) { [weak self] in
            withExtendedLifetime(resources) {
                actions?.release()
                instance.moduleWillDestroy()
                let detail = instance.handle(.destroy)
                self?.appendLog(
                    for: item,
                    message: ModuleLifecycleEvent.destroy.rawValue
                        + (detail.isEmpty ? "" : " · " + detail)
                )
            }
        }
        pinnedModuleIDs.remove(item.id)
        idleClock.forget(item.id)
        graph.remove(item.id)
        liveModulesInCreationOrder.removeAll {
            $0.id == item.id
        }
        serviceContainer.modules[item.id] = nil
        instances[item.id] = nil
        moduleStates[item.id] = .destroyed
    }

    /// 先算完整受影响集合，再修改实例、服务缓存和入口。拒绝安全卸载时不产生部分清理。
    func unloadModule(_ item: ModuleDescriptor, policy: ModuleUnloadPolicy) {
        guard !disabledModuleIDs.contains(item.id) else {
            return
        }
        let downstream = graph.transitiveConsumers(of: [item.id])
        if policy != .cascade,
            let client = liveModulesInCreationOrder.first(where: {
                $0.id != item.id && downstream.contains($0.id)
            })
        {
            reportError(.unloadRejected(module: item.type, consumer: client.type))
            return
        }
        let victims = policy == .cascade ? downstream : [item.id]
        var release = victims
        if policy == .releaseUnused {
            let upstream = graph.transitiveProviders(of: victims)
            let keep = Set(
                liveModulesInCreationOrder.compactMap { candidate -> ObjectIdentifier? in
                    guard !victims.contains(candidate.id) else {
                        return nil
                    }
                    return !upstream.contains(candidate.id) || isProtectedFromReclamation(candidate)
                        ? candidate.id : nil
                }
            )
            release.formUnion(upstream.subtracting(graph.transitiveProviders(of: keep)))
        }
        for candidate in graph.releaseOrder(liveModulesInCreationOrder)
        where release.contains(candidate.id) {
            releaseModuleInstance(candidate)
        }
        history.removeAll {
            victims.contains($0.0.id)
        }
        canGoBack = !history.isEmpty
        for (key, provider) in moduleCatalog.services {
            if case .factory(let owner, _) = provider, victims.contains(owner.id) {
                serviceContainer.application[key] = nil
                applicationContext.serviceStore.evict(
                    ServiceFactoryKey(owner: owner.id, service: key)
                )
                serviceContainer.scene[key] = nil
                serviceContainer.session[key] = nil
            }
        }
        for id in victims {
            events.cancel(id)
        }
        disabledModuleIDs.formUnion(victims)
        for id in victims {
            moduleStates[id] = .disabled
            startupDurations[id] = nil
            if let entry = modulesByID[id] {
                appendLog(for: entry, message: "已卸载")
            }
        }
        rebuildModuleCatalog()
    }
}
