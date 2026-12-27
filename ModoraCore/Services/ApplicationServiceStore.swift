import Foundation

/// 管理同一应用上下文内的共享工厂缓存。每个管理器在注入期间持有自己的租约。
/// 只提交当前事务所属容器的租约，失败时仅清除无人持有的临时条目。
@MainActor
final class ApplicationServiceStore {
    private var services: [ServiceFactoryKey: SharedServiceEntry] = [:]

    /// 以提供者和服务契约共同标识，避免不同注册表中的同名工厂互相覆盖。
    /// 各管理器保留自己的租约；最后一个窗口回滚或卸载时不会误删其他窗口仍使用的对象。
    func acquire(_ key: ServiceFactoryKey, factory: ServiceFactory) throws -> SharedServiceEntry {
        // 当前事务再次解析由 ServiceContainer 自己的租约命中。别的窗口不得读取未提交对象。
        // resolve 是同步 API，不能在主线程等待另一个窗口 prepare，否则会形成死锁。
        if let old = services[key] {
            if old.committed {
                return old
            }
            if old.inUse {
                throw ModoraError.serviceInitializing(factory.type)
            }
        }
        let entry = SharedServiceEntry(try factory.make())
        services[key] = entry
        return entry
    }

    func evict(_ key: ServiceFactoryKey) {
        if services[key]?.inUse == false {
            services[key] = nil
        }
    }

    func prune() {
        services = services.filter {
            $0.value.committed || $0.value.inUse
        }
    }

    func commit(_ leases: Dictionary<ObjectIdentifier, ServiceLease>.Values) {
        for lease in leases {
            lease.entry.committed = true
        }
    }

    func releaseUnused() {
        services = services.filter {
            $0.value.inUse
        }
    }
}

struct ServiceFactoryKey: Hashable {
    let owner: ObjectIdentifier
    let service: ObjectIdentifier
}

@MainActor
final class SharedServiceEntry {
    let value: Any
    private struct Holder {
        weak var lease: ServiceLease?
    }
    private var holders = [Holder]()
    func retainLease(_ lease: ServiceLease) {
        holders.removeAll {
            $0.lease == nil
        }
        holders.append(Holder(lease: lease))
    }
    var inUse: Bool {
        holders.contains {
            $0.lease != nil
        }
    }
    var committed = false
    init(_ value: Any) {
        self.value = value
    }
}

/// 租约随事务快照共同存活。使用弱表检测使用者，避免在任意线程的 deinit 修改共享状态。
@MainActor
final class ServiceLease {
    let entry: SharedServiceEntry
    init(_ entry: SharedServiceEntry) {
        self.entry = entry
        entry.retainLease(self)
    }
}
