import Foundation

/// 仅在当前窗口的同一条命令内有效。计划只持有描述与标识，不延长组件或服务寿命。
package struct ModuleUnloadPlan {
    package let disabled: Set<ModuleDescriptor.ID>
    package let releaseOrder: [ModuleDescriptor]
    let scopes: Set<UUID>
    let exitingPage: ModuleDescriptor?
}

extension ModoraManager {
    /// 计算阶段不退出页面、不触发业务回调。先判断所有阻塞条件，再按依赖顺序筛选实例。
    /// releaseUnused 额外释放未使用的上游，但不禁用它们的注册入口。
    func makeUnloadPlan(
        for item: ModuleDescriptor,
        policy: ModuleUnloadPolicy
    ) -> Result<ModuleUnloadPlan, ModoraError> {
        let impact = dependencies.impact(of: item.id, cascade: policy == .cascade)
        let downstream = impact.modules
        if policy != .cascade,
            let hit = (retainedEntries + inactivePages).first(where: { $0.uses(downstream) }),
            let scope = hit.scope
        {
            return .failure(.unloadRejected(module: item.type, consumer: scope.owner.type))
        }
        // 独立页面没有模块实例，不能靠 creationOrder 发现它对提供者的占用。
        if policy != .cascade, let page = pageScope, page.owner.id != item.id,
            downstream.contains(page.owner.id)
        {
            return .failure(.unloadRejected(module: item.type, consumer: page.owner.type))
        }
        if policy != .cascade, let client = resourceScopes.consumer(of: downstream) {
            return .failure(.unloadRejected(module: item.type, consumer: client.type))
        }
        if policy != .cascade,
            let client = storage.creationOrder.first(where: {
                $0.id != item.id && downstream.contains($0.id)
            })
        {
            return .failure(.unloadRejected(module: item.type, consumer: client.type))
        }
        let victims = policy == .cascade ? downstream : [item.id]
        var release = victims
        if policy == .releaseUnused {
            let upstream = dependencies.graph.transitiveProviders(of: victims)
            var keep = Set(
                storage.creationOrder.compactMap { candidate -> ObjectIdentifier? in
                    guard !victims.contains(candidate.id) else {
                        return nil
                    }
                    return !upstream.contains(candidate.id) || isProtectedFromReclamation(candidate)
                        ? candidate.id : nil
                }
            )
            for entry in inactivePages {
                keep.insert(entry.view.id)
                if let scope = entry.scope { keep.formUnion(scope.providers) }
            }
            if let page = pageScope, !victims.contains(page.owner.id) {
                keep.insert(page.owner.id)
            }
            release.formUnion(
                upstream.subtracting(dependencies.graph.transitiveProviders(of: keep))
            )
        }

        return .success(
            ModuleUnloadPlan(
                disabled: victims,
                releaseOrder: dependencies.graph.releaseOrder(storage.creationOrder).filter {
                    release.contains($0.id)
                },
                scopes: policy == .cascade ? resourceScopes.matching(downstream) : [],
                exitingPage: impact.exitPage ? pageScope?.owner.descriptor : nil
            )
        )
    }
}

extension ModoraManager {
    package func isProtectedFromReclamation(_ item: ModuleDescriptor) -> Bool {
        (retainedEntries + inactivePages).contains { $0.uses([item.id]) }
            || item.id == activeModuleID
            || storage.pinned.contains(item.id)
            || item.type.retentionPolicy == .permanent
            || eventState?.isBusy(item.id) == true
            || (!resourceScopes.isEmpty && resourceScopes.protects(item.id))
    }
}
