import ModoraCore
import Foundation

extension ServiceResolutionCoordinator {
    func resolveFactory(
        _ descriptor: ServiceDescriptor,
        key: ObjectIdentifier,
        parent: ServiceScope?
    ) throws -> Any {
        let start = transaction.factoryPath.isEmpty ? transaction.timingStart : nil
        defer { transaction.record(\.services, since: start) }
        let type = descriptor.factory.type
        let factory = descriptor.factory
        let definition = try factory.definition()
        if let parent {
            // 长期缓存不允许隐式捕获其他可卸载模块的工厂，否则卸载后缓存仍可绕过目录。
            if descriptor.module != nil
                && (parent == .application || parent == .scene || parent == .session)
            {
                throw mismatch(type)
            }
            guard parent.permits(definition.scope) else {
                throw mismatch(type)
            }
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
        let value = try cachedValue(descriptor, key: key, parent: parent)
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
    private func build(_ factory: ServiceFactory, parent: ServiceScope?) throws -> Any {
        let definition = try factory.definition()
        let context = ServiceDependencies()
        guard definition.contextual else {
            return try definition.make(context)
        }
        guard
            !transaction.factoryPath.contains(where: {
                $0 == factory.type
            })
        else {
            throw ModoraError.circularDependency(transaction.factoryPath + [factory.type])
        }
        transaction.factoryPath.append(factory.type)
        context.lookup = {
            try resolve($0, parent: definition.scope == .transient ? parent : definition.scope)
        }
        defer {
            context.lookup = nil
            transaction.factoryPath.removeLast()
        }
        return try definition.make(context)
    }

    private func cachedValue(
        _ descriptor: ServiceDescriptor,
        key: ObjectIdentifier,
        parent: ServiceScope?
    ) throws -> Any {
        let factory = descriptor.factory
        let definition = try factory.definition()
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
                    changes.sharedDependencies = SharedDependencies()
                    defer {
                        changes.sharedDependencies = parentTrace
                    }
                    let value = try build(factory, parent: parent)
                    return (value, changes.sharedDependencies ?? SharedDependencies())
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
            let value = try build(factory, parent: parent)
            manager.serviceContainer.scene[key] = value
            return value
        case .session:
            guard page != nil && parent != .module || owner?.type.lifetime != .application else {
                throw mismatch(factory.type)
            }
            if let value = manager.serviceContainer.session[key] {
                return value
            }
            let value = try build(factory, parent: parent)
            manager.serviceContainer.session[key] = value
            return value
        case .module:
            guard let owner, owner.routeSource == nil else {
                throw mismatch(factory.type)
            }
            if let value = manager.serviceContainer.modules[owner.id]?[key] {
                return value
            }
            let value = try build(factory, parent: parent)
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
            let value = try build(factory, parent: parent)
            if transaction.candidatePage === page {
                page.values[key] = value
            } else {
                transaction.pageDelta[key] = value
            }
            return value
        case .transient:
            let value = try build(factory, parent: parent)
            try changes.sharedDependencies?.append(descriptor)
            return value
        }
    }
}

extension ServiceScope {
    /// 作用域是偏序关系。会话和模块是否可组合还取决于实际模块能否跨登录存活。
    func permits(_ child: ServiceScope) -> Bool {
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
