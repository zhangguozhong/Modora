import Foundation

/// 旧手写注入入口。新对象直接使用三个属性包装器。
/// 由宿主自行构造的对象也可以在模块的 inject 或路由方法中调用 context.bind。
@MainActor
public protocol ServiceInjectable {
    func modoraInject(_ context: InjectionContext) throws
}

/// 旧标记没有可用的成员绑定实现时，显式绑定必须立即报告，不能假装成功。
public enum LegacyBindingError: Error {
    case requiresManualBinding
}
public extension ServiceInjectable {
    func modoraInject(_ context: InjectionContext) throws {
        // context.bind(Model()) 的构造发生在路由闭包中，包装器已经接入当前事务。
        guard context.acceptsLegacyMarker else { throw LegacyBindingError.requiresManualBinding }
        if Swift.type(of: self as Any) is AnyClass {
            guard context.recipient === self as AnyObject else {
                throw LegacyBindingError.requiresManualBinding
            }
        } else if context.recipient != nil {
            throw LegacyBindingError.requiresManualBinding
        }
    }
}

public extension InjectionContext {
    @discardableResult
    func bind<T: ServiceInjectable>(_ value: T) throws -> T {
        // 手写钩子中的嵌套 bind 必须独立验证，不能借用父对象的自动绑定许可。
        let inline = Self.constructingContext === self && recipient == nil && !acceptsLegacyMarker
        try invokeHook(value, constructed: inline)
        return value
    }
}

extension InjectionContext {
    /// 只有当前构造事务确实绑定过包装器，默认的兼容实现才能直接返回。
    /// 业务钩子抛出的错误一律交由事务回滚，包括它内部调用旧接口时抛出的错误。
    private func invokeHook<T: ServiceInjectable>(_ object: T, constructed: Bool) throws {
        guard lookup != nil else { throw ModoraError.injectionEnded }
        let reference = Swift.type(of: object as Any) is AnyClass ? object as AnyObject : nil
        if let reference {
            if boundRecipients?.contains(reference) == true { return }
            if !bindingPath.insert(ObjectIdentifier(reference)).inserted {
                throw ModoraError.circularDependency([Swift.type(of: object)])
            }
        }
        defer {
            if let reference { bindingPath.remove(ObjectIdentifier(reference)) }
        }
        let previous = acceptsLegacyMarker
        acceptsLegacyMarker = constructed && constructedBindings
        defer { acceptsLegacyMarker = previous }
        try withRecipient(object) { try object.modoraInject(self) }
        if let reference {
            if boundRecipients == nil {
                boundRecipients = NSHashTable(options: [.weakMemory, .objectPointerPersonality])
            }
            boundRecipients?.add(reference)
        }
    }

    /// 仅核对交付的根实例。租约身份与对象关联，不枚举成员，也不保留对象。
    package func finishConstruction(_ value: Any) throws {
        if Swift.type(of: value) is AnyClass {
            let root = value as AnyObject
            try ScopeLease.checkOwner(root, lease: lease, manager: manager)
        }
        if let object = value as? any ServiceInjectable {
            try invokeHook(object, constructed: true)
        }
    }

    /// 缓存子模型不得反向延长页面租约。
    func withRecipient(_ value: Any, _ bind: () throws -> Void) throws {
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
        try bind()
    }
}
