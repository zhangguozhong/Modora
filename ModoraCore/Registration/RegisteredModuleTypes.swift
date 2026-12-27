import Foundation

/// 保留泛型调用携带的协议遵循信息，减少启动时的动态转换。
/// 进程级缓存只存元类型。读写均持锁，实例和服务由各个 ModoraManager 独立管理。
package final class RegisteredModuleTypes: @unchecked Sendable {
    package static let shared = RegisteredModuleTypes()
    private let mutex = NSLock()
    private var table: [ObjectIdentifier: ModuleDescriptor] = [:]

    package func remember(_ descriptor: ModuleDescriptor) {
        mutex.lock()
        defer {
            mutex.unlock()
        }
        table[descriptor.id] = descriptor
    }

    private func snapshot() -> [ObjectIdentifier: ModuleDescriptor] {
        mutex.lock()
        defer {
            mutex.unlock()
        }
        return table
    }

    /// 类型发现只读取一次。先按源类型去重，再按实际注册身份合并路由提供者与宏锚点。
    /// 业务声明的静态 getter 在锁外执行，防止工厂注册重入进程缓存。
    @MainActor
    func collect(
        _ types: [Any.Type],
        factories: [ServiceFactory]
    ) -> (modules: [ModuleDescriptor], services: [ServiceDescriptor]) {
        var seen = Set<ObjectIdentifier>()
        var identities = Set<ObjectIdentifier>()
        var modules: [ModuleDescriptor] = []
        var services: [ServiceDescriptor] = []
        let known = snapshot()
        for type in types {
            let id = ObjectIdentifier(type)
            guard seen.insert(id).inserted else {
                continue
            }
            let record: ModoraRegistration
            if let cached = known[id] {
                record = ModoraRegistration(cached)
            } else if let source = type as? any ModoraRegistrationSource.Type {
                record = source.modoraRegistration
            } else {
                continue
            }
            if let item = record.descriptor, identities.insert(item.id).inserted {
                modules.append(item)
            }
            if let factory = record.factory {
                services.append(ServiceDescriptor(id: id, module: nil, factory: factory()))
            }
        }
        services += factories.map {
            ServiceDescriptor(id: ObjectIdentifier($0.identity), module: nil, factory: $0)
        }
        return (modules, services)
    }
}
