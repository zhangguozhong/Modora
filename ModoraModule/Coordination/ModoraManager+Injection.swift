import ModoraCore
import ModoraPresentation
import Foundation

extension ModoraManager {
    // 先沿实际服务请求递归解析依赖。必须先检查当前路径，再复用待发布的实例，
    // 否则循环依赖可能被误判为共享依赖。退出注入时立即使解析器失效。
    package func buildInitializationPlan(
        for item: ModuleDescriptor,
        transaction: OperationTransaction
    ) throws -> any ApplicationModule {
        guard item.routeSource == nil else {
            throw ModoraError.notNavigable(item.type)
        }
        if let instance = instances[item.id] {
            return instance
        }
        // 超过预算时在构造函数和注入之前拒绝重试，避免反复创建有副作用的候选实例。
        guard events.pool.admits(item.id, limits: configuration.taskLimits) else {
            transaction.cancellationReason = .capacity
            throw ModoraError.initializationFailed(
                module: item.type,
                underlying: ModuleWorkError.busy
            )
        }
        let modules = transaction.modules(in: self)
        if modules.dependencyResolutionPath.contains(where: {
            $0.id == item.id
        }) {
            throw ModoraError.circularDependency(
                (modules.dependencyResolutionPath + [item]).map {
                    $0.type
                }
            )
        }
        if let instance = modules.pendingInstances[item.id] {
            return instance
        }
        modules.dependencyResolutionPath.append(item)
        let services = ServiceResolver.makeContext(
            in: self,
            for: item,
            transaction: transaction,
            page: nil
        )
        defer {
            modules.dependencyResolutionPath.removeLast()
            services.close()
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
        instanceOrigins[item.id] = OperationOrigin.Instance()
        return try withModuleCallback(item.id) {
            let module = services.constructing { item.type.init() }
            modules.pendingInstances[item.id] = module
            do {
                try transaction.validate(in: self)
                if let failure = services.bindingFailure { throw failure }
                services.recipient = module
                try module.modoraInject(services)
                try transaction.validate(in: self)
                try module.inject(services)
                try transaction.validate(in: self)
            } catch {
                retireOrigin(item.id)
                modules.pendingInstances[item.id] = nil
                moduleStates[item.id] = .failed
                services.lookup = nil
                services.cleanup?.release()
                module.moduleWillDestroy()
                _ = module.handle(.destroy)
                services.cleanup?.invalidate()
                if error is CancellationError {
                    throw error
                }
                throw error as? ModoraError
                    ?? .initializationFailed(module: item.type, underlying: error)
            }
            if let bag = services.cleanup {
                storage.cleanup[item.id] = bag
            }
            // 工厂与实例提供者共享依赖边。空集合没有反向索引，也无须为叶节点创建字典项。
            if !services.dependencies.isEmpty {
                dependencies.register(item.id, providers: services.dependencies)
            }
            // 提供者递归返回后才加入使用者，保证后续 prepare 和 create 按依赖顺序执行。
            modules.pendingActivationOrder.append(item)
            return module
        }
    }
}
