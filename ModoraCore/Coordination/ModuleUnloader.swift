import Foundation

extension ModoraManager {
    /// 主动销毁不禁用注册入口。仍被其他实例使用时必须保留提供者。
    func destroyIfUnused(_ item: ModuleDescriptor) {
        if let visible = pageScope, visible.owner.id != item.id, visible.providers.contains(item.id)
        {
            reportError(.destructionRejected(module: item.type, consumer: visible.owner.type))
            return
        }
        // 独立路由没有模块实例。销毁展示不等同于禁用入口，同组外部组件继续持有自己的租约。
        if item.routeProvider != nil {
            if standalonePresentation?.id == item.id {
                exitModule(item)
                history.removeAll()
            } else {
                history.removeAll {
                    $0.0.id == item.id
                }
            }
            canGoBack = !history.isEmpty
            lastError = nil
            return
        }
        if let user = routeScopes.consumer(of: [item.id]) {
            reportError(.destructionRejected(module: item.type, consumer: user.type))
            return
        }
        if let user = storage.creationOrder.first(where: {
            dependencies.graph.providers[$0.id]?.contains(item.id) == true
        }) {
            reportError(.destructionRejected(module: item.type, consumer: user.type))
        } else {
            lastError = nil
            releaseModuleInstance(item)
        }
    }

    /// 先固定依赖逆序，一次性更新创建索引。运行中的事件仍由事件池负责延迟销毁。
    func releaseBatch(_ ordered: [ModuleDescriptor]) {
        guard !ordered.isEmpty else {
            return
        }
        if ordered.count == storage.creationOrder.count {
            storage.creationOrder.removeAll(keepingCapacity: true)
        } else {
            let ids = Set(ordered.map(\.id))
            storage.creationOrder.removeAll {
                ids.contains($0.id)
            }
        }
        for item in ordered {
            releaseModuleInstance(item, preservingHistory: true, indexed: false)
        }
    }

    // 先退出页面、清理资源并发出销毁事件，再移除实例引用。保留历史时，返回操作会重新构造页面。
    func releaseModuleInstance(
        _ item: ModuleDescriptor,
        preservingHistory: Bool = false,
        indexed: Bool = true
    ) {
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
        if canGoBack != !history.isEmpty {
            canGoBack = !history.isEmpty
        }
        // 在延迟清理或事件取消之前撤销，避免旧任务向同类型的新实例写入。
        let retiring = callbackOrigin(item.id)
        retireOrigin(item.id)
        events.cancel(item.id)
        moduleStates[item.id] = .destroying
        let actions = storage.cleanup.removeValue(forKey: item.id)
        let resources = serviceContainer.modules[item.id]
        events.pool.retire(item.id, graph: dependencies.graph, live: instances) { [weak self] in
            // 事件池可能在同类型模块重建后才执行清理。销毁回调不能借用新实例的身份。
            OperationOrigin.$current.withValue(retiring) {
                withExtendedLifetime(resources) {
                    actions?.release()
                    instance.moduleWillDestroy()
                    let detail = instance.handle(.destroy)
                    actions?.invalidate()
                    self?.appendLog(
                        for: item,
                        message: ModuleLifecycleEvent.destroy.rawValue
                            + (detail.isEmpty ? "" : " · " + detail)
                    )
                }
            }
        }
        storage.pinned.remove(item.id)
        reclamationTimer.forget(item.id)
        dependencies.remove(item.id)
        if indexed {
            storage.creationOrder.removeAll {
                $0.id == item.id
            }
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
        switch makeUnloadPlan(for: item, policy: policy) {
        case .failure(let error): reportError(error)
        case .success(let plan): ModuleUnloader.apply(plan, in: self)
        }
    }
}

/// 计划与执行分离，只有通过全部检查的计划才能修改窗口。
@MainActor
enum ModuleUnloader {
    /// 退出和销毁回调可以同步提交下一条命令。这里不挂起、不重新查表，
    /// 串行队列保证后续窗口切换不会插入本次释放过程。
    static func apply(_ plan: ModuleUnloadPlan, in manager: ModoraManager) {
        let victims = plan.disabled
        // 路由入口不再出现在模块创建序列里，必须单独结束可见页面。
        if let item = manager.standalonePresentation, victims.contains(item.id) {
            manager.exitModule(item)
            manager.history.removeAll()
        } else if let page = plan.exitingPage {
            manager.exitModule(page)
        }
        if !plan.scopes.isEmpty {
            manager.finishResolvedScopes(plan.scopes)
        }
        manager.releaseBatch(plan.releaseOrder)
        // 绑定到子应用的路由组禁用时，只移除该组历史，保留子应用其他入口。
        manager.history.removeAll { entry, route in
            if victims.contains(entry.id) {
                return true
            }
            guard let route,
                let source = manager.catalog.routes.source(
                    for: ObjectIdentifier(Swift.type(of: route))
                )
            else {
                return false
            }
            return victims.contains(source)
        }
        manager.canGoBack = !manager.history.isEmpty
        for (key, provider) in manager.catalog.services.entries {
            if case .factory(let descriptor) = provider, let owner = descriptor.module,
                victims.contains(owner.id)
            {
                manager.serviceContainer.application[key] = nil
                manager.applicationContext.serviceStore.evict(
                    ServiceFactoryKey(owner: owner.id, service: key)
                )
                manager.serviceContainer.scene[key] = nil
                manager.serviceContainer.session[key] = nil
            }
        }
        for id in victims {
            manager.events.cancel(id)
        }
        manager.discardNavigation(affectedBy: victims)
        manager.disabledModuleIDs.formUnion(victims)
        for id in victims {
            manager.moduleStates[id] = .disabled
            manager.startupDurations[id] = nil
            manager.startupMetrics[id] = nil
            if let entry = manager.modulesByID[id] {
                manager.appendLog(for: entry, message: "已卸载")
            }
        }
        manager.rebuildRegistrationCatalog()
    }
}
