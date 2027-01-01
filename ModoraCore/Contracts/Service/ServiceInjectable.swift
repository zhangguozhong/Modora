import Foundation

/// 仅用于需要显式绑定的预建对象或自定义注入钩子。普通对象由包装器在初始化时自行接入。
/// 每个实现必须明确绑定自己负责的属性。一次事务可能构造多个对象，其他对象成功解析
/// 服务不能证明当前实例已绑定。钩子应传播绑定错误，让外层事务撤销已完成的工作。
@MainActor
public protocol ServiceInjectable {
    func modoraInject(_ context: InjectionContext) throws
}

public extension InjectionContext {
    @discardableResult
    func bind<T: ServiceInjectable>(_ value: T) throws -> T {
        try invokeHook(value)
        return value
    }
}

extension InjectionContext {
    /// 按实例去重，不能用事务级状态推断任意返回对象已经绑定。
    /// 业务钩子抛出的错误一律交由事务回滚，包括嵌套绑定子对象时抛出的错误。
    private func invokeHook<T: ServiceInjectable>(_ object: T) throws {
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
            try invokeHook(object)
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
