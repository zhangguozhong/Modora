import Foundation

/// 独立工厂既可单独传给管理器，也可继续通过模块的 factories 声明。
@MainActor
public struct ServiceFactory {
    package final class Identity {}
    package let identity = Identity()
    package var overridesRegistration = false
    package let type: Any.Type
    package let engine: any FactoryEngine
    package init(type: Any.Type, engine: any FactoryEngine) {
        self.type = type
        self.engine = engine
    }
}

/// 仅向共享解析栈说明对模块依赖的限制。具体缓存寿命及工厂之间的匹配规则归 Service。
package protocol DependencyBoundary {
    var allowsModule: Bool {
        get
    }
    var moduleOwned: Bool {
        get
    }
}

/// 每个工厂都携带确定的解析实现。注册和首次使用之间无需扫描协议或查询管理器扩展。
@MainActor
package protocol FactoryEngine {
    func resolve(
        _ descriptor: ServiceDescriptor,
        request: ServiceResolutionCoordinator,
        key: ObjectIdentifier,
        parent: (any DependencyBoundary)?
    ) throws -> Any
    func evict(_ key: ObjectIdentifier, owner: ObjectIdentifier, in manager: ModoraManager)
}
