import ModoraCore
import Foundation

/// 每个窗口只在首次访问服务后持有缓存。模块销毁回调结束前，调用方继续持有被移出的资源。
@MainActor
private final class WindowServiceCache: ServiceCache {
    var values: ServiceContainer

    init(generation: UUID) {
        values = ServiceContainer(generation: generation)
    }

    var cachedCount: Int {
        values.application.count + values.scene.count + values.session.count
            + values.modules.values.reduce(0) {
                $0 + $1.count
            }
    }
    func resetSession(to generation: UUID) {
        // 先移除旧会话对象，最后才允许新会话重用保留下来的窗口缓存。
        values.session.removeAll()
        values.generation = generation
    }
    func detach(_ owner: ObjectIdentifier) -> [ObjectIdentifier: Any]? {
        values.modules.removeValue(forKey: owner)
    }
}

extension ApplicationServiceStore: SharedServiceCache {}
extension ApplicationContext {
    var serviceStore: ApplicationServiceStore {
        if let store = sharedCache as? ApplicationServiceStore {
            return store
        }
        let store = ApplicationServiceStore()
        sharedCache = store
        return store
    }
}

extension ModoraManager {
    private var cache: WindowServiceCache {
        if let cache = serviceCache as? WindowServiceCache {
            return cache
        }
        let cache = WindowServiceCache(generation: contextGeneration)
        serviceCache = cache
        return cache
    }
    var serviceContainer: ServiceContainer {
        get {
            cache.values
        }
        _modify {
            yield &cache.values
        }
    }
}

/// 同一事务的所有嵌套工厂共享一份写时复制快照。只有最终提交才发布跨窗口租约。
@MainActor
final class ServiceTransaction: TransactionParticipant {
    var original: ServiceContainer
    var acquiredEntries: [SharedServiceEntry] = []
    /// 仅在同步构造应用级服务时开启。嵌套工厂调用结束即恢复父级记录。
    var sharedDependencies: SharedServiceDependencies?
    init(_ manager: ModoraManager) {
        original = manager.serviceContainer
    }
    func commit(in manager: ModoraManager) {
        if !acquiredEntries.isEmpty {
            manager.applicationContext.serviceStore.commit(acquiredEntries)
        }
    }
    func rollback(in manager: ModoraManager) {
        manager.serviceContainer = original
        manager.applicationContext.serviceStore.prune()
    }
}

extension OperationTransaction {
    func snapshot(in manager: ModoraManager) -> ServiceTransaction {
        if let changes = serviceParticipant as? ServiceTransaction {
            return changes
        }
        let changes = ServiceTransaction(manager)
        serviceParticipant = changes
        return changes
    }
}

extension ApplicationContext {
    /// 应用主动停止且所有窗口释放后，可清理不再使用的进程级缓存。
    public func releaseUnusedServices() {
        sharedCache?.releaseUnused()
    }

}
