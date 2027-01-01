import ModoraCore
import Foundation

/// 管理同一应用上下文内的共享工厂缓存。每个管理器在注入期间持有自己的租约。
/// 只提交当前事务所属容器的租约，失败时仅清除无人持有的临时条目。
@MainActor
final class ApplicationServiceStore {
    private var services: [ServiceFactoryKey: SharedServiceEntry] = [:]

    /// 以提供者和服务契约共同标识，避免不同注册表中的同名工厂互相覆盖。
    /// 各管理器保留自己的租约；最后一个窗口回滚或卸载时不会误删其他窗口仍使用的对象。
    func acquire(
        _ key: ServiceFactoryKey,
        factory: ServiceFactory,
        make: () throws -> (Any, SharedServiceDependencies)
    ) throws -> SharedServiceEntry {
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
        let (value, dependencies) = try make()
        let entry = SharedServiceEntry(
            value,
            identity: factory.identity,
            dependencies: dependencies
        )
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

    func commit(_ entries: [SharedServiceEntry]) {
        for entry in entries {
            entry.committed = true
        }
    }

    func releaseUnused() {
        // 直接租约只能说明窗口读取了哪些根服务。父服务命中共享缓存时不再执行构造器，
        // 其他窗口未必为其子服务创建本地租约。先合并所有活跃根的传递依赖，再统一清扫。
        // 只记录注册键，不建立对象间的额外强引用，最后一个根退出后一次即可清空整条链。
        var live = Set<ServiceFactoryKey>()
        for (key, entry) in services where entry.inUse {
            live.insert(key)
            entry.dependencies.collectApplicationKeys(into: &live)
        }
        services = services.filter {
            live.contains($0.key)
        }
    }
}

struct ServiceFactoryKey: Hashable {
    let owner: ObjectIdentifier
    let service: ObjectIdentifier
}

/// 仅保存类型、注册身份及作用域，不保存业务闭包。强持有手动工厂的空身份对象，
/// 防止原窗口关闭后地址被重用。命中已有子服务时也要合并其传递依赖。
@MainActor
struct SharedServiceDependencies {
    private struct Requirement {
        let type: Any.Type
        let owner: ObjectIdentifier
        let scope: ServiceScope
        let identity: ServiceFactory.Identity
    }
    private var requirements: [ObjectIdentifier: Requirement] = [:]

    mutating func append(
        _ descriptor: ServiceDescriptor,
        children: SharedServiceDependencies? = nil
    ) throws {
        let factory = descriptor.factory
        requirements[ObjectIdentifier(factory.type)] = Requirement(
            type: factory.type,
            owner: descriptor.id,
            scope: try factory.definition().scope,
            identity: factory.identity
        )
        if let children {
            requirements.merge(children.requirements) { existing, _ in
                existing
            }
        }
    }

    /// 追踪记录已经展开了所有层级，包括经瞬时工厂间接取得的应用级依赖。
    func collectApplicationKeys(into keys: inout Set<ServiceFactoryKey>) {
        for (key, requirement) in requirements where requirement.scope == .application {
            keys.insert(ServiceFactoryKey(owner: requirement.owner, service: key))
        }
    }

    func validate(_ catalog: ServiceCatalog, service: Any.Type) throws {
        for (key, requirement) in requirements {
            guard !catalog.conflicts.contains(key),
                case .factory(let descriptor) = catalog.entries[key],
                descriptor.id == requirement.owner,
                try descriptor.factory.definition().scope == requirement.scope
            else {
                throw ModoraError.incompatibleServiceConfiguration(
                    service: service,
                    dependency: requirement.type
                )
            }
        }
    }
}

@MainActor
final class SharedServiceEntry {
    let dependencies: SharedServiceDependencies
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
    // 保留手动传入的工厂身份，避免地址被重用后误命中另一套配置。
    private let identity: ServiceFactory.Identity
    init(_ value: Any, identity: ServiceFactory.Identity, dependencies: SharedServiceDependencies) {
        self.dependencies = dependencies
        self.identity = identity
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
