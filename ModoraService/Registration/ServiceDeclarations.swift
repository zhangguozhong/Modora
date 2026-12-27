@_exported import ModoraCore

/// 为页面和 ViewModel 生成属性绑定代码，无需运行时遍历属性。
@attached(member, names: named(modoraInject))
@attached(extension, conformances: ServiceInjectable)
public macro Injectable() = #externalMacro(module: "ModoraMacros", type: "InjectableMacro")

/// 自动注册无参 final class。需要自定义构造器或依赖参数时使用 ServiceFactory。
@attached(peer, names: prefixed(__modoraEntry_))
@attached(extension, conformances: ServiceProviding, names: named(modoraFactory))
public macro Service(_ contract: Any.Type? = nil, scope: ServiceScope = .session) =
    #externalMacro(module: "ModoraMacros", type: "ServiceMacro")

extension ServiceFactory {
    private init(
        type: Any.Type,
        scope: ServiceScope,
        contextual: Bool,
        factory: @escaping (ServiceDependencies) throws -> Any
    ) {
        self.init(
            type: type,
            engine: ServiceEngine(scope: scope, contextual: contextual, make: factory)
        )
    }

    /// 兼容已有无参闭包。闭包从外部直接捕获的引用无法参与依赖检查。
    public init<T>(_ type: T.Type, scope: ServiceScope, make: @escaping () throws -> T) {
        self.init(type: type, scope: scope, contextual: false) { _ in
            try make()
        }
    }

    /// 通过参数显式解析依赖。构造器只负责同步组装，依赖模块的异步准备统一由外层事务完成。
    public init<T>(
        _ type: T.Type,
        scope: ServiceScope,
        build: @escaping (ServiceDependencies) throws -> T
    ) {
        self.init(type: type, scope: scope, contextual: true, factory: build)
    }
}

/// 宏展开调用的编译期约束入口。注册器只读取元类型，不在扫描线程调用业务工厂。
public func modoraServiceType<T: ServiceProviding>(_ type: T.Type) -> AnyClass {
    type
}
