import Foundation

/// 使用类型和闭包声明服务。长生命周期工厂应避免捕获短生命周期的会话状态。
@MainActor
public struct ServiceFactory {
    let type: Any.Type
    let scope: ServiceScope
    let make: () throws -> Any
    public init<T>(_ type: T.Type, scope: ServiceScope, make: @escaping () throws -> T) {
        self.type = type
        self.scope = scope
        self.make = make
    }
}
