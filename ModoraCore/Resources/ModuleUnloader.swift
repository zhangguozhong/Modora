import Foundation

extension ModoraManager {
    /// 主动销毁不禁用注册入口。仍被其他实例使用时必须保留提供者。
    func destroyIfUnused(_ item: ModuleDescriptor) {
        if let hit = (retainedEntries + inactivePages).first(where: { $0.uses([item.id]) }),
            let page = hit.scope
        {
            reportError(.destructionRejected(module: item.type, consumer: page.owner.type))
            return
        }
        if let visible = pageScope, visible.owner.id != item.id, visible.providers.contains(item.id)
        {
            reportError(.destructionRejected(module: item.type, consumer: visible.owner.type))
            return
        }
        // 独立路由没有模块实例。销毁展示不等同于禁用入口，同组外部组件继续持有自己的租约。
        if item.routeSource != nil {
            if standalonePresentation?.id == item.id {
                presentationOperations?.exitModule(item)
                discardRetainedPages()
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
        if let user = resourceScopes.consumer(of: [item.id]) {
            reportError(.destructionRejected(module: item.type, consumer: user.type))
            return
        }
        if let user = storage.creationOrder.first(where: {
            dependencies.graph.providers[$0.id]?.contains(item.id) == true
        }) {
            reportError(.destructionRejected(module: item.type, consumer: user.type))
        } else {
            lastError = nil
            moduleOperations?.releaseInstance(item)
        }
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
package enum ModuleUnloader {
    /// 退出和销毁回调可以同步提交下一条命令。这里不挂起、不重新查表，
    /// 串行队列保证后续窗口切换不会插入本次释放过程。
    static func apply(_ plan: ModuleUnloadPlan, in manager: ModoraManager) {
        let hadPage = manager.presentation != nil
        let victims = plan.disabled
        manager.purgeInactiveStacks(victims)
        manager.removeAffectedPages(victims)
        // 路由入口不再出现在模块创建序列里，必须单独结束可见页面。
        if let item = manager.standalonePresentation, victims.contains(item.id) {
            manager.presentationOperations?.exitModule(item)
        } else if manager.presentation != nil, let page = plan.exitingPage {
            manager.presentationOperations?.exitModule(page)
        }
        // 失去当前访问也可能源于接收方失效或页面专用依赖被卸载。物理区段
        // 随之关闭，必须先取消全部保留交互，再删除轻量历史，避免留下悬挂结果。
        if hadPage && manager.presentation == nil {
            manager.discardRetainedPages()
            manager.history.removeAll()
        }
        if !plan.scopes.isEmpty {
            manager.finishResolvedScopes(plan.scopes)
        }
        manager.moduleOperations?.releaseBatch(plan.releaseOrder)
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
                descriptor.factory.engine.evict(key, owner: owner.id, in: manager)
            }
        }
        for id in victims {
            manager.eventState?.cancel(id)
        }
        manager.discardNavigation(affectedBy: victims)
        manager.disabledModuleIDs.formUnion(victims)
        for id in victims {
            manager.moduleStates[id] = .disabled
            manager.capabilities.moduleWindow?.discardMetrics(id)
            if let entry = manager.modulesByID[id] {
                manager.appendLog(for: entry, message: "已卸载")
            }
        }
        manager.rebuildRegistrationCatalog()
    }
}
