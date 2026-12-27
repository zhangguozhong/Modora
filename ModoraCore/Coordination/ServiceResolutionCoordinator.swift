import Foundation

/// 解析期间临时借用窗口、作用域和当前事务。只有模块来源才进入模块初始化计划。
/// 工厂调用不持有缓存字典的 inout 访问权，递归构造另一个服务不会触发独占访问冲突。
@MainActor
struct ServiceResolutionCoordinator {
    let manager: ModoraManager
    let owner: ModuleDescriptor?
    let page: PageScope?
    let transaction: OperationTransaction
    let services: InjectionContext

    func resolve(_ type: Any.Type, parent: ServiceScope? = nil) throws -> Any {
        let key = ObjectIdentifier(type)
        guard !manager.catalog.services.conflicts.contains(key) else {
            throw ModoraError.duplicateService(type)
        }
        guard let source = manager.catalog.services.entries[key] else {
            throw ModoraError.missingService(module: owner?.type ?? type, service: type)
        }
        switch source {
        case .module(let provider):
            // 窗口实例不能进入应用共享缓存。会话缓存也不能延长可单独卸载的模块寿命。
            guard parent != .application && parent != .scene && parent != .session,
                page != nil && parent != .module || owner?.type.lifetime != .application
                    || provider.type.lifetime != .session
            else {
                throw mismatch(type)
            }
            if let value = directArgument(key, parent: parent) {
                return value
            }
            if services.executingAction && manager.instances[provider.id] == nil {
                throw ModoraError.serviceInitializing(type)
            }
            let value = try manager.buildInitializationPlan(for: provider, transaction: transaction)
            if provider.id != owner?.id {
                // 已经就绪的提供者不会进入 pendingInstances，仍须响应执行中的卸载。
                transaction.touch(provider.id)
                services.dependencies.insert(provider.id)
                if parent == .module {
                    services.persistentProviders.insert(provider.id)
                }
            }
            if let owner {
                manager.appendLog(for: owner, message: "注入 \(type) ← \(provider.name)")
            }
            return value
        case .factory(let descriptor):
            let factory = descriptor.factory
            if let parent {
                // 长期缓存不允许隐式捕获其他可卸载模块的工厂，否则卸载后缓存仍可绕过目录。
                if descriptor.module != nil
                    && (parent == .application || parent == .scene || parent == .session)
                {
                    throw mismatch(type)
                }
                guard parent.permits(factory.scope) else {
                    throw mismatch(type)
                }
            }
            if let provider = descriptor.module, provider.id != owner?.id {
                services.dependencies.insert(provider.id)
                transaction.touch(provider.id)
                if page != nil && (factory.scope == .module || parent == .module) {
                    services.persistentProviders.insert(provider.id)
                }
            }
            if let value = directArgument(key, parent: parent) {
                return value
            }
            let value = try cachedValue(descriptor, key: key, parent: parent)
            if services.lease != nil, Swift.type(of: value) is AnyClass {
                let id = ObjectIdentifier(value as AnyObject)
                switch factory.scope {
                case .page: services.cachedChildren.insert(id)
                case .transient: break
                default:
                    services.sharedRoots.insert(id)
                    services.cachedChildren.insert(id)
                }
            }
            return value
        }
    }

    /// 预取只代替操作体对同一参数的第一次直接读取。瞬时工厂可能没有父作用域，
    /// 所以还要检查构造栈，防止嵌套解析抢走参数或绕过原有寿命约束。
    private func directArgument(_ key: ObjectIdentifier, parent: ServiceScope?) -> Any? {
        guard services.executingAction, parent == nil, transaction.factoryPath.isEmpty else {
            return nil
        }
        return services.preparedValues?.removeValue(forKey: key)
    }

    private func mismatch(_ type: Any.Type) -> ModoraError {
        .lifetimeMismatch(
            module: transaction.factoryPath.last ?? owner?.type ?? type,
            service: type
        )
    }

    /// 只在缓存未命中时进入构造栈。瞬时对象可能被父对象持有，必须继承父对象的寿命限制。
    private func build(_ factory: ServiceFactory, parent: ServiceScope?) throws -> Any {
        let context = ServiceDependencies()
        guard factory.contextual else {
            return try factory.make(context)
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
            try resolve($0, parent: factory.scope == .transient ? parent : factory.scope)
        }
        defer {
            context.lookup = nil
            transaction.factoryPath.removeLast()
        }
        return try factory.make(context)
    }

    private func cachedValue(
        _ descriptor: ServiceDescriptor,
        key: ObjectIdentifier,
        parent: ServiceScope?
    ) throws -> Any {
        let factory = descriptor.factory
        switch factory.scope {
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
                    let parentTrace = transaction.sharedDependencies
                    transaction.sharedDependencies = SharedDependencies()
                    defer {
                        transaction.sharedDependencies = parentTrace
                    }
                    let value = try build(factory, parent: parent)
                    return (value, transaction.sharedDependencies ?? SharedDependencies())
                }
                try entry.dependencies.validate(manager.catalog.services, service: factory.type)
                manager.serviceContainer.application[key] = ServiceLease(entry)
                if !entry.committed {
                    transaction.acquiredEntries.append(entry)
                }
            }
            transaction.sharedDependencies?.append(descriptor, children: entry.dependencies)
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
            guard let owner, owner.routeProvider == nil else {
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
            transaction.sharedDependencies?.append(descriptor)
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
