import Foundation

/// 只在工厂构造栈内有效。调用者可以声明真实依赖，不能保存解析器跨事务获取其他窗口的服务。
@MainActor
public final class ServiceDependencies {
    var lookup: ((Any.Type) throws -> Any)?
    public func resolve<T>(_ type: T.Type) throws -> T {
        guard let lookup else {
            throw ModoraError.injectionEnded
        }
        guard let value = try lookup(type) as? T else {
            throw ModoraError.invalidService(type)
        }
        return value
    }
}

/// 独立工厂既可单独传给管理器，也可继续通过模块的 factories 声明。
@MainActor
public struct ServiceFactory {
    final class Identity {}
    let identity = Identity()
    let type: Any.Type
    let scope: ServiceScope
    let make: (ServiceDependencies) throws -> Any
    let contextual: Bool

    /// 兼容已有无参闭包。闭包从外部直接捕获的引用无法参与依赖检查。
    public init<T>(_ type: T.Type, scope: ServiceScope, make: @escaping () throws -> T) {
        self.type = type
        self.scope = scope
        self.make = { _ in
            try make()
        }
        contextual = false
    }

    /// 通过参数显式解析依赖。构造器只负责同步组装，依赖模块的异步准备统一由外层事务完成。
    public init<T>(
        _ type: T.Type,
        scope: ServiceScope,
        build: @escaping (ServiceDependencies) throws -> T
    ) {
        self.type = type
        self.scope = scope
        self.make = build
        contextual = true
    }
}
