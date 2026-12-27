import Foundation

extension ModoraManager {
    // 先沿实际服务请求递归解析依赖。必须先检查当前路径，再复用待发布的实例，
    // 否则循环依赖可能被误判为共享依赖。退出注入时立即使解析器失效。
    func buildInitializationPlan(
        for item: ModuleDescriptor,
        transaction: ModuleActivationTransaction
    ) throws -> any ApplicationModule {
        if let instance = instances[item.id] {
            return instance
        }
        if transaction.dependencyResolutionPath.contains(where: {
            $0.id == item.id
        }) {
            throw ModoraError.circularDependency(
                (transaction.dependencyResolutionPath + [item]).map {
                    $0.type
                }
            )
        }
        if let instance = transaction.pendingInstances[item.id] {
            return instance
        }
        transaction.dependencyResolutionPath.append(item)
        let services = InjectionContext()
        defer {
            transaction.dependencyResolutionPath.removeLast()
            services.lookup = nil
            services.cleanup = nil
        }
        var dependencies = Set<ModuleDescriptor.ID>()
        services.lookup = { [unowned self] type in
            let key = ObjectIdentifier(type)
            guard !self.moduleCatalog.invalidServices.contains(key) else {
                throw ModoraError.duplicateService(type)
            }
            guard let source = self.moduleCatalog.services[key] else {
                throw ModoraError.missingService(module: item.type, service: type)
            }
            switch source {
            case .factory(let owner, let factory):
                let value = try self.serviceContainer.value(
                    factory,
                    for: item,
                    provider: owner,
                    store: self.applicationContext.serviceStore
                )
                if owner.id != item.id {
                    dependencies.insert(owner.id)
                }
                return value
            case .module(let provider):
                guard item.type.lifetime != .application || provider.type.lifetime != .session
                else {
                    throw ModoraError.lifetimeMismatch(module: item.type, service: type)
                }
                let value = try self.buildInitializationPlan(
                    for: provider,
                    transaction: transaction
                )
                dependencies.insert(provider.id)
                self.appendLog(for: item, message: "注入 \(type) ← \(provider.name)")
                return value
            }
        }
        // 发布 initializing 也会同步通知 Combine 订阅者。若回调使事务失效，恢复旧状态，
        // 此时尚未分配实例，也就没有可供常规回滚遍历的计划项。
        let previousState = moduleStates[item.id]
        moduleStates[item.id] = .initializing
        do {
            try transaction.validate(in: self)
        } catch {
            moduleStates[item.id] = previousState
            throw error
        }
        let module = item.type.init()
        transaction.pendingInstances[item.id] = module
        do {
            try transaction.validate(in: self)
            try module.inject(services)
        } catch {
            transaction.pendingInstances[item.id] = nil
            moduleStates[item.id] = .failed
            services.lookup = nil
            services.cleanup?.release()
            module.moduleWillDestroy()
            _ = module.handle(.destroy)
            throw error as? ModoraError
                ?? .initializationFailed(module: item.type, underlying: error)
        }
        if let bag = services.cleanup {
            cleanupActionsByModule[item.id] = bag
        }
        // 工厂与实例提供者共享依赖边。空集合没有反向索引，也无须为叶节点创建字典项。
        if !dependencies.isEmpty {
            graph.record(item.id, dependencies: dependencies)
        }
        // 提供者递归返回后才加入使用者，保证后续 prepare 和 create 按依赖顺序执行。
        transaction.pendingActivationOrder.append(item)
        return module
    }
}
