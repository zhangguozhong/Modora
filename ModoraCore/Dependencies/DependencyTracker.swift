/// 每个窗口只有一份依赖索引。模块图保留值语义，页面临时边叠加到同一张图中，
/// 独立组件只登记反向索引，批量释放不会扫描所有窗口对象。
@MainActor
package final class DependencyTracker {
    package typealias ID = ModuleDescriptor.ID
    package private(set) var graph = DependencyGraph()
    package private(set) var page: ResourceScope?
    let components = ScopeStore()

    package func register(_ owner: ID, providers: Set<ID>) {
        graph.record(owner, dependencies: providers)
    }
    package func remove(_ owner: ID) {
        graph.remove(owner)
    }

    /// 级联只沿长期依赖传播。临时页面需要退出时返回标记，由卸载执行阶段统一处理。
    func impact(of id: ID, cascade: Bool) -> (modules: Set<ID>, exitPage: Bool) {
        let all = graph.transitiveConsumers(of: [id])
        guard cascade, let page, page.owner.id != id, all.contains(page.owner.id),
            !page.providers.isEmpty
        else {
            return (all, false)
        }
        var permanent = graph
        permanent.record(page.owner.id, dependencies: page.moduleProviders)
        let modules = permanent.transitiveConsumers(of: [id])
        return (
            modules, !modules.contains(page.owner.id) && !page.providers.isDisjoint(with: modules)
        )
    }

    /// 页面级依赖不改变子应用的长期依赖。页面退出后立即解除临时依赖边。
    package func detach() -> ResourceScope? {
        let old = page
        if let old, !old.providers.isEmpty {
            graph.record(old.owner.id, dependencies: old.moduleProviders)
        }
        page = nil
        return old
    }
    package func replacePageScope(_ next: ResourceScope?) {
        let previous = page
        // 同一入口反复访问时只比较最终集合，不先拆旧边再建相同的新边。
        // 上一页的临时依赖不能误并入长期集合。
        let hasTemporaryEdges = previous?.providers.isEmpty == false
        if let previous, hasTemporaryEdges {
            if let next, next.owner.id == previous.owner.id, !next.providers.isEmpty {
                next.moduleProviders.formUnion(previous.moduleProviders)
            } else {
                graph.record(previous.owner.id, dependencies: previous.moduleProviders)
            }
        }
        page = next
        if let next, !next.providers.isEmpty {
            if previous?.owner.id != next.owner.id || !hasTemporaryEdges {
                next.moduleProviders.formUnion(graph.providers[next.owner.id] ?? [])
            }
            let dependencies = next.moduleProviders.union(next.providers)
            if graph.providers[next.owner.id] != dependencies {
                graph.record(next.owner.id, dependencies: dependencies)
            }
        }
        previous?.release()
    }
    /// 模块级工厂依赖与入口同寿命，切换页面时仍应保留。
    package func recordPersistent(_ providers: Set<ObjectIdentifier>, for owner: ModuleDescriptor) {
        guard !providers.isEmpty else {
            return
        }
        if page?.owner.id == owner.id {
            page?.moduleProviders.formUnion(providers)
        }
        graph.record(owner.id, dependencies: (graph.providers[owner.id] ?? []).union(providers))
    }

    /// 延迟请求成功后才添加依赖。访问来自独立组件时，即使 owner 与当前页相同，
    /// 也不能把其临时依赖合并到页面。模块级缓存则需要跨页面持续保护。
    package func commitDeferred(
        _ services: InjectionContext,
        owner: ModuleDescriptor,
        page: ResourceScope?
    ) {
        let added = services.dependencies
        if let page, page !== self.page {
            // 外部组件的临时边只属于本次解析，不能并入正在展示的同模块页面。
            components.add(added, to: page)
            recordPersistent(services.persistentProviders, for: owner)
            return
        }
        if let current = self.page, current.owner.id == owner.id {
            if page != nil {
                if current.providers.isEmpty {
                    current.moduleProviders = graph.providers[owner.id] ?? []
                }
                current.providers.formUnion(added)
                current.moduleProviders.formUnion(services.persistentProviders)
            } else {
                current.moduleProviders.formUnion(added)
            }
        }
        graph.record(owner.id, dependencies: (graph.providers[owner.id] ?? []).union(added))
    }
}
