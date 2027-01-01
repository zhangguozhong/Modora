import ModoraCore
/// 只在工厂构造栈内有效。调用者可以声明真实依赖，不能保存解析器跨事务获取其他窗口的服务。
@MainActor
public final class ServiceDependencies {
    package init() {}
    package var lookup: ((Any.Type) throws -> Any)?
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
