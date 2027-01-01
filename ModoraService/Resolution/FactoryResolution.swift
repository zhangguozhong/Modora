import ModoraCore
import Foundation

extension ServiceResolutionCoordinator {
    func resolveFactory(
        _ descriptor: ServiceDescriptor,
        definition: ServiceEngine,
        key: ObjectIdentifier,
        parent: ServiceScope?
    ) throws -> Any {
        // 独立工厂不得读取候选页刚创建的缓存，嵌套依赖也走同一检查。
        if transaction.synchronousServicesOnly, let candidate = manager.pendingUI?.owner,
            candidate !== transaction,
            let saved = candidate.serviceParticipant as? ServiceTransaction
        {
            let cache = manager.serviceContainer
            if cache.session[key] != nil && saved.original.session[key] == nil
                || cache.scene[key] != nil && saved.original.scene[key] == nil
                || cache.application[key] != nil && saved.original.application[key] == nil
            {
                throw ModoraError.serviceInitializing(descriptor.factory.type)
            }
        }
        let start = transaction.factoryPath.isEmpty ? transaction.timingStart : nil
        defer { transaction.record(\.services, since: start) }
        let type = descriptor.factory.type
        if let parent, !parent.permits(definition.scope, moduleProvider: descriptor.module != nil) {
            throw mismatch(type)
        }
        if let provider = descriptor.module, provider.id != owner?.id {
            services.dependencies.insert(provider.id)
            transaction.touch(provider.id)
            if page != nil && (definition.scope == .module || parent == .module) {
                services.persistentProviders.insert(provider.id)
            }
        }
        if let value = directArgument(key, parent: parent) {
            return value
        }
        let value = try cachedValue(descriptor, definition: definition, key: key, parent: parent)
        if services.lease != nil, Swift.type(of: value) is AnyClass {
            let id = ObjectIdentifier(value as AnyObject)
            switch definition.scope {
            case .page: services.cachedChildren.insert(id)
            case .transient: break
            default:
                services.sharedRoots.insert(id)
                services.cachedChildren.insert(id)
            }
        }
        return value
    }

    /// 只在缓存未命中时进入构造栈。瞬时对象可能被父对象持有，必须继承父对象的寿命限制。
    private func build(
        _ type: Any.Type,
        definition: ServiceEngine,
        parent: ServiceScope?
    ) throws -> Any {
        let context = ServiceDependencies()
        guard !transaction.factoryPath.contains(where: { $0 == type }) else {
            throw ModoraError.circularDependency(transaction.factoryPath + [type])
        }
        transaction.factoryPath.append(type)
        // 瞬时依赖沿用实际持有方的边界，避免借瞬时对象把页面凭据带入共享缓存。
        let lifetime = definition.scope.effectiveLifetime(parent: parent)
        context.lookup = { try resolve($0, parent: lifetime) }
        defer {
            context.lookup = nil
            transaction.factoryPath.removeLast()
        }
        if let lifetime, lifetime != .page {
            return try ServiceAccessContext.buildShared { try definition.make(context) }
        }
        // 属性初始化期间会暂时退出外层构造上下文。页面工厂必须显式恢复同一事务，
        // 否则子模型的包装器会误用默认应用根。缓存子模型仍不持有父级租约。
        if lifetime == .page, !services.executingAction {
            return try services.checkedBuild { try definition.make(context) }
        }
        return try definition.make(context)
    }

    private func cachedValue(
        _ descriptor: ServiceDescriptor,
        definition: ServiceEngine,
        key: ObjectIdentifier,
        parent: ServiceScope?
    ) throws -> Any {
        let factory = descriptor.factory
        let changes = transaction.snapshot(in: manager)
        switch definition.scope {
        case .application:
            let entry: SharedServiceEntry
            if let lease = manager.serviceContainer.application[key] {
                entry = lease.entry
                try entry.dependencies.validate(manager.catalog.services, service: factory.type)
            } else {
                entry = try manager.applicationContext.serviceStore.acquire(
                    ServiceFactoryKey(owner: descriptor.id, service: key),
                    factory: factory
                ) {
                    let parentTrace = changes.sharedDependencies
                    changes.sharedDependencies = SharedServiceDependencies()
                    defer {
                        changes.sharedDependencies = parentTrace
                    }
                    let value = try build(factory.type, definition: definition, parent: parent)
                    return (value, changes.sharedDependencies ?? SharedServiceDependencies())
                }
                try entry.dependencies.validate(manager.catalog.services, service: factory.type)
                manager.serviceContainer.application[key] = ServiceLease(entry)
                if !entry.committed {
                    changes.acquiredEntries.append(entry)
                }
            }
            try changes.sharedDependencies?.append(descriptor, children: entry.dependencies)
            return entry.value
        case .scene:
            if let value = manager.serviceContainer.scene[key] {
                return value
            }
            let value = try build(factory.type, definition: definition, parent: parent)
            manager.serviceContainer.scene[key] = value
            return value
        case .session:
            guard page != nil && parent != .module || owner?.type.lifetime != .application else {
                throw mismatch(factory.type)
            }
            if let value = manager.serviceContainer.session[key] {
                return value
            }
            let value = try build(factory.type, definition: definition, parent: parent)
            manager.serviceContainer.session[key] = value
            return value
        case .module:
            guard let owner, owner.routeSource == nil else {
                throw mismatch(factory.type)
            }
            if let value = manager.serviceContainer.modules[owner.id]?[key] {
                return value
            }
            let value = try build(factory.type, definition: definition, parent: parent)
            manager.serviceContainer.modules[owner.id, default: [:]][key] = value
            return value
        case .page:
            guard let page else {
                throw mismatch(factory.type)
            }
            if page.rootKeys.contains(key) {
                guard let root = page.externalRoot else {
                    throw ModoraError.injectionEnded
                }
                return root
            }
            if let value = transaction.pageDelta[key] ?? page.values[key] {
                return value
            }
            // 页面缓存强持有子对象。子对象的包装器不能反向持有同一页面的租约，
            // 否则最后一个外部结果释放后，页面缓存与租约会形成环。
            let previousLease = services.lease
            services.lease = nil
            defer { services.lease = previousLease }
            let value = try build(factory.type, definition: definition, parent: parent)
            if transaction.candidatePage === page {
                page.values[key] = value
            } else {
                transaction.pageDelta[key] = value
            }
            return value
        case .transient:
            let value = try build(factory.type, definition: definition, parent: parent)
            try changes.sharedDependencies?.append(descriptor)
            return value
        }
    }
}

extension ServiceScope {
    /// 瞬时工厂不建立缓存，继承实际持有者的限制。根节点没有持有者时保留 nil。
    func effectiveLifetime(parent: ServiceScope?) -> ServiceScope? {
        self == .transient ? parent : self
    }

    /// 作用域是偏序关系。会话和模块是否可组合还取决于实际模块能否跨登录存活。
    func permits(_ child: ServiceScope, moduleProvider: Bool = false) -> Bool {
        // 预检和运行时共用同一判定。长期缓存不能通过瞬时工厂间接持有可卸载模块。
        if moduleProvider && !allowsModule { return false }
        if child == .transient || child == .application {
            return true
        }
        switch self {
        case .application: return false
        case .scene: return child == .scene
        case .session: return child == .scene || child == .session
        case .module: return child != .page
        case .page, .transient: return true
        }
    }
}
