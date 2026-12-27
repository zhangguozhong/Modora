import Foundation

/// 页面和普通对象的注入入口。@Injectable 生成此方法，框架只在构建时调用一次。
/// 由宿主自行构造的对象也可以在模块的 inject 或路由方法中调用 context.bind。
@MainActor
public protocol ServiceInjectable {
    func modoraInject(_ context: InjectionContext) throws
}

public extension InjectionContext {
    @discardableResult
    func bind<T: ServiceInjectable>(_ value: T) throws -> T {
        guard lookup != nil else {
            throw ModoraError.injectionEnded
        }
        // 由工厂缓存的嵌套模型不能再强持有父组件租约，否则模型与作用域会互相保活。
        let previous = recipient
        recipient = Swift.type(of: value) is AnyClass ? value as AnyObject : nil
        let original = lease
        if original != nil, !cachedChildren.isEmpty,
            cachedChildren.contains(ObjectIdentifier(value as AnyObject))
        {
            lease = nil
        }
        defer {
            recipient = previous
            lease = original
        }
        try value.modoraInject(self)
        return value
    }
}
