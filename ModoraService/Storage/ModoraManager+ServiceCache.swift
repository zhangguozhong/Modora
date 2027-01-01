import ModoraCore
import Foundation

extension ModoraManager {
    func independentService<T>(_ type: T.Type) throws -> T {
        // 仅放行无需模块 prepare 的独立同步工厂。不要跨挂起点借用导航事务。
        if let p = pendingUI, p.waiting, let t = p.owner, currentOperation === t, acceptsInput,
            !isDisconnected, t.generation == contextGeneration, !t.isCancelled,
            case .factory(let d) = catalog.services.entries[ObjectIdentifier(type)], d.module == nil
        {
            try Task.checkCancellation()
            let before = serviceContainer
            let delta = t.serviceParticipant as? ServiceTransaction
            // readyService 的缓存命中路径不进入工厂，必须在借出缓存前拒绝同键候选值。
            let key = ObjectIdentifier(type)
            if let prior = delta?.original,
                (before.scene[key] != nil && prior.scene[key] == nil
                    || before.session[key] != nil && prior.session[key] == nil
                    || before.application[key] != nil && prior.application[key] == nil)
            {
                throw ModoraError.serviceInitializing(type)
            }
            return try scheduler.separate {
                currentOperation = nil
                defer { currentOperation = t }
                guard
                    let value = try resolveOnDemand(
                        type,
                        optional: false,
                        authorization: {
                            guard self.pendingUI === p, p.owner === t, p.waiting,
                                self.contextGeneration == t.generation && !t.isCancelled
                            else { throw CancellationError() }
                        }
                    )
                else { throw ModoraError.injectionEnded }
                // 把独立成功写入合并到候选事务的回滚基线。不会发布候选值。
                if let delta {
                    for (k, v) in serviceContainer.session where before.session[k] == nil {
                        delta.original.session[k] = v
                    }
                    for (k, v) in serviceContainer.scene where before.scene[k] == nil {
                        delta.original.scene[k] = v
                    }
                    for (k, v) in serviceContainer.application where before.application[k] == nil {
                        delta.original.application[k] = v
                    }
                }
                return value
            }
        }
        throw ModoraError.injectionEnded
    }

    /// 只在窗口队列消费时读取已提交的独立缓存。目录更新、重置和断开都按队列顺序生效。
    /// 模块提供者还需要记录使用关系，页面服务需要租约，二者继续走完整解析路径。
    func cachedService<T>(
        _ type: Any.Type,
        as result: T.Type,
        committed: ServiceContainer? = nil
    ) throws -> T? {
        let key = ObjectIdentifier(type)
        guard !catalog.services.conflicts.contains(key),
            case .factory(let entry) = catalog.services.entries[key], entry.module == nil
        else {
            return nil
        }
        let cache = committed ?? serviceContainer
        // resetSession 先切换代次，稍后才清理旧对象。同步读取与事务初始快照都必须
        // 经过这里，避免刚构造的新模型读到上一个账号或旧窗口的实例。
        switch try entry.factory.definition().scope {
        case .session:
            guard cache.generation == contextGeneration else { return nil }
            return cache.session[key] as? T
        case .scene:
            guard cache.generation == contextGeneration else { return nil }
            return cache.scene[key] as? T
        case .application:
            guard let shared = cache.application[key]?.entry, shared.committed else {
                return nil
            }
            try shared.dependencies.validate(catalog.services, service: type)
            return shared.value as? T
        case .module, .page, .transient: return nil
        }
    }

    /// 同步路径不调用工厂、不启动模块，不读取其它事务中的暂存实例。
    func readyService<T>(_ type: T.Type, optional: Bool) throws -> T? {
        let key = ObjectIdentifier(type)
        guard !catalog.services.conflicts.contains(key) else {
            throw ModoraError.duplicateService(type)
        }
        guard catalog.services.entries[key] != nil else {
            if optional { return nil }
            throw ModoraError.missingService(module: ModoraManager.self, service: type)
        }
        // 异步 prepare 暂停期间只允许看到事务开始前的已提交快照。
        let snapshot = (currentOperation?.serviceParticipant as? ServiceTransaction)?.original
        guard let result = try cachedService(type, as: type, committed: snapshot) else {
            throw InjectionError.notReady(type)
        }
        return result
    }
}
