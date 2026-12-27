import Foundation

/// 独立服务只提供构造描述，不参与模块启动、页面导航和生命周期分发。
public protocol ServiceProviding: AnyObject {
    @MainActor
    static var modoraFactory: ServiceFactory {
        get
    }
}

/// 宏展开调用的编译期约束入口。注册器只读取元类型，不在扫描线程调用业务工厂。
public func modoraServiceType<T: ServiceProviding>(_ type: T.Type) -> AnyClass {
    type
}

/// 注册身份与缓存所有者分离。独立工厂使用稳定的注册身份，模块工厂随所属模块禁用。
@MainActor
struct ServiceDescriptor {
    let id: ObjectIdentifier
    let module: ModuleDescriptor?
    let factory: ServiceFactory
}

@MainActor
struct ServiceCatalog {
    enum Provider {
        case module(ModuleDescriptor)
        case factory(ServiceDescriptor)
    }
    private(set) var entries: [ObjectIdentifier: Provider] = [:]
    private(set) var conflicts = Set<ObjectIdentifier>()

    mutating func add(_ type: Any.Type, _ provider: Provider, issues: inout [ModoraError]) {
        let key = ObjectIdentifier(type)
        guard entries[key] == nil else {
            conflicts.insert(key)
            issues.append(.duplicateService(type))
            return
        }
        entries[key] = provider
    }

    /// 只对显式传入的工厂按注册实例隔离。相同工厂值复制到多个窗口时仍共享 application 服务。
    static func independent(_ types: [Any.Type], factories: [ServiceFactory]) -> [ServiceDescriptor]
    {
        var seen = Set<ObjectIdentifier>()
        var result = types.compactMap { type -> ServiceDescriptor? in
            guard let provider = type as? any ServiceProviding.Type,
                seen.insert(ObjectIdentifier(provider)).inserted
            else {
                return nil
            }
            return ServiceDescriptor(
                id: ObjectIdentifier(provider),
                module: nil,
                factory: provider.modoraFactory
            )
        }
        result += factories.map {
            ServiceDescriptor(id: ObjectIdentifier($0.identity), module: nil, factory: $0)
        }
        return result
    }
}
