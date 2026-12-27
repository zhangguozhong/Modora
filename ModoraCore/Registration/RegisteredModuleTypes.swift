import Foundation

/// 保留泛型调用携带的协议遵循信息，减少启动时的动态转换。
/// 进程级缓存只存元类型。读写均持锁，实例和服务由各个 ModoraManager 独立管理。
final class RegisteredModuleTypes: @unchecked Sendable {
    static let shared = RegisteredModuleTypes()
    private let mutex = NSLock()
    private var table: [ObjectIdentifier: ModuleDescriptor] = [:]

    func remember(_ descriptor: ModuleDescriptor) {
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

    private func normalize(_ type: Any.Type) -> Any.Type {
        // 注册器返回的都是类；仅显式传入结构体或枚举时才检查提供者协议。
        if !(type is AnyClass), let provider = type as? any RouteProviding.Type {
            return modoraRouteType(provider)
        }
        return type
    }

    /// 先取得只读快照再做协议判断，避免在锁内执行外部类型的代码。
    /// 仅对显式传入或没有宏能力记录的类型做协议转换。
    func descriptors(for source: [Any.Type]) -> [ModuleDescriptor] {
        var seen = Set<ModuleDescriptor.ID>()
        let known = snapshot()
        return source.compactMap { type -> ModuleDescriptor? in
            // 测试或宿主显式传入提供者时，统一映射到自动发现使用的同一个元类型。
            let type: Any.Type = normalize(type)
            let id = ObjectIdentifier(type)
            guard seen.insert(id).inserted else {
                return nil
            }
            if let descriptor = known[id] {
                return descriptor
            }
            // 手动传入的类型和旧式注册项没有缓存，按实际遵循的业务协议分类。
            if let group = type as? any RouteRegistration.Type {
                return ModuleDescriptor(group: group)
            }
            let event = type as? any SystemEventHandling.Type
            let launch = type as? any ApplicationLaunchRegistration.Type
            if let app = type as? any SubApplication.Type {
                return ModuleDescriptor(app: app, event: event, launch: launch)
            }
            if let service = type as? any BizModule.Type {
                return ModuleDescriptor(service: service, event: event, launch: launch)
            }
            return nil
        }
    }
}
