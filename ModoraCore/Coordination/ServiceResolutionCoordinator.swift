import Foundation

/// 解析期间临时借用窗口、作用域和当前事务。只有模块来源才进入模块初始化计划。
/// 工厂调用不持有缓存字典的 inout 访问权，递归构造另一个服务不会触发独占访问冲突。
@MainActor
package struct ServiceResolutionCoordinator {
    package let manager: ModoraManager
    package let owner: ModuleDescriptor?
    package let page: ResourceScope?
    package let transaction: OperationTransaction
    package let services: InjectionContext

    package func resolve(_ type: Any.Type, parent: (any DependencyBoundary)? = nil) throws -> Any {
        let key = ObjectIdentifier(type)
        guard !manager.catalog.services.conflicts.contains(key) else {
            throw ModoraError.duplicateService(type)
        }
        guard let source = manager.catalog.services.entries[key] else {
            throw ModoraError.missingService(module: owner?.type ?? type, service: type)
        }
        switch source {
        case .module(let provider):
            guard !transaction.synchronousServicesOnly else {
                throw ModoraError.serviceInitializing(type)
            }
            // 窗口实例不能进入应用共享缓存。会话缓存也不能延长可单独卸载的模块寿命。
            guard parent?.allowsModule != false,
                page != nil && parent?.moduleOwned != true || owner?.type.lifetime != .application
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
            let value = try manager.requireModules().buildInitializationPlan(
                for: provider,
                transaction: transaction
            )
            if provider.id != owner?.id {
                // 已经就绪的提供者不会进入 pendingInstances，仍须响应执行中的卸载。
                transaction.touch(provider.id)
                services.dependencies.insert(provider.id)
                if parent?.moduleOwned == true {
                    services.persistentProviders.insert(provider.id)
                }
            }
            if let owner {
                manager.appendLog(for: owner, message: "注入 \(type) ← \(provider.name)")
            }
            return value
        case .factory(let descriptor):
            if transaction.synchronousServicesOnly && descriptor.module != nil {
                throw ModoraError.serviceInitializing(type)
            }
            return try descriptor.factory.engine.resolve(
                descriptor,
                request: self,
                key: key,
                parent: parent
            )

        }
    }

    /// 预取只代替操作体对同一参数的第一次直接读取。瞬时工厂可能没有父作用域，
    /// 所以还要检查构造栈，防止嵌套解析抢走参数或绕过原有寿命约束。
    package func directArgument(_ key: ObjectIdentifier, parent: (any DependencyBoundary)?) -> Any?
    {
        guard services.executingAction, parent == nil, transaction.factoryPath.isEmpty else {
            return nil
        }
        return services.preparedValues?.removeValue(forKey: key)
    }

    package func mismatch(_ type: Any.Type) -> ModoraError {
        .lifetimeMismatch(
            module: transaction.factoryPath.last ?? owner?.type ?? type,
            service: type
        )
    }
}
