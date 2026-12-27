import Foundation

/// 注册描述保留旧拦截器所需的元数据。是否应创建实例只由建表时判定，
/// 来源则用于卸载挂载到其他子应用的路由组，两种身份不能互相替代。
package struct RouteDescriptor {
    package init(
        registration: ModuleDescriptor,
        destination: ModuleDestination,
        source: ObjectIdentifier?,
        requiresInstance: Bool
    ) {
        self.registration = registration
        self.destination = destination
        self.source = source
        self.requiresInstance = requiresInstance
    }

    package let registration: ModuleDescriptor
    package let destination: ModuleDestination
    package let source: ObjectIdentifier?
    package let requiresInstance: Bool
}

/// Core 保存窗口对应的查询接口，索引构建、冲突检测以及路由查找由 Router 提供。
@MainActor
package protocol RouteIndex: AnyObject {
    func register(
        _ item: ModuleDescriptor,
        destinations: [ModuleDestination],
        byID: [ObjectIdentifier: ModuleDescriptor],
        disabled: Set<ObjectIdentifier>,
        issues: inout [ModoraError]
    )
    func source(for key: ObjectIdentifier) -> ObjectIdentifier?
    func canOpen(_ key: ObjectIdentifier) -> Bool
    func lookup(_ type: Any.Type) -> Result<RouteDescriptor, ModoraError>
}

@MainActor
package struct RouteDirectory {
    package var index: (any RouteIndex)?
    package func source(for key: ObjectIdentifier) -> ObjectIdentifier? {
        index?.source(for: key)
    }
    package func canOpen(_ key: ObjectIdentifier) -> Bool {
        index?.canOpen(key) ?? false
    }
    package func lookup(_ type: Any.Type) -> Result<RouteDescriptor, ModoraError> {
        index?.lookup(type) ?? .failure(.routeNotFound(type))
    }
}
