import Foundation

/// 注册身份与缓存所有者分离。独立工厂使用稳定的注册身份，模块工厂随所属模块禁用。
@MainActor
package struct ServiceDescriptor {
    package let id: ObjectIdentifier
    package let module: ModuleDescriptor?
    package let factory: ServiceFactory
}

@MainActor
package struct ServiceCatalog {
    package enum Provider {
        case module(ModuleDescriptor)
        case factory(ServiceDescriptor)
    }
    package private(set) var entries: [ObjectIdentifier: Provider] = [:]
    package private(set) var conflicts = Set<ObjectIdentifier>()

    package mutating func add(_ type: Any.Type, _ provider: Provider, issues: inout [ModoraError]) {
        let key = ObjectIdentifier(type)
        guard entries[key] == nil else {
            conflicts.insert(key)
            issues.append(.duplicateService(type))
            return
        }
        entries[key] = provider
    }

}
