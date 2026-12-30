import ModoraCore

/// 仅保存不可变的构造策略。窗口缓存和事务快照由请求携带，工厂自身不保留管理器。
@MainActor
struct ServiceEngine: FactoryEngine {
    /// 仅类型化工厂提供完整的构造参数。动态闭包在真正执行时继续校验。
    let dependencies: [Any.Type]?
    let scope: ServiceScope
    let make: (ServiceDependencies) throws -> Any

    func resolve(
        _ descriptor: ServiceDescriptor,
        request: ServiceResolutionCoordinator,
        key: ObjectIdentifier,
        parent: (any DependencyBoundary)?
    ) throws -> Any {
        if let parent, !(parent is ServiceScope) {
            throw request.mismatch(descriptor.factory.type)
        }
        return try request.resolveFactory(
            descriptor,
            definition: self,
            key: key,
            parent: parent as? ServiceScope
        )
    }
    /// 仅撤销本窗口的强引用。其他窗口仍在使用的对象由既有租约保护。
    func evict(_ key: ObjectIdentifier, owner: ObjectIdentifier, in manager: ModoraManager) {
        manager.serviceContainer.application[key] = nil
        manager.applicationContext.serviceStore.evict(ServiceFactoryKey(owner: owner, service: key))
        manager.serviceContainer.scene[key] = nil
        manager.serviceContainer.session[key] = nil
    }
}

extension ServiceFactory {
    /// 仅允许由本功能的构造器创建的描述进入缓存，避免错误类型被当作另一种寿命处理。
    func definition() throws -> ServiceEngine {
        guard let value = engine as? ServiceEngine else {
            throw ModoraError.invalidService(type)
        }
        return value
    }
}
