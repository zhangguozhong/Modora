import ModoraCore
import Foundation

extension ModoraManager {
    /// 从当前窗口直接获取服务，无需页面、路由或子应用。模块和页面作用域必须通过对应的注入上下文解析。
    /// 直接获取的模块实例按显式启动处理，直至卸载或相应生命周期结束。
    public func service<T>(_ type: T.Type) async throws -> T {
        if pendingUI?.waiting == true,
            case .factory(let d) = catalog.services.entries[ObjectIdentifier(type)], d.module == nil
        {
            return try independentService(type)
        }
        return try await serviceRequest(type, page: nil, standalone: type) { context in
            try context.resolve(type)
        }
    }

    /// 为宿主构造的 View、VC 或 ViewModel 显式指定窗口。返回值及已绑定的包装器共享租约。
    /// 释放最后一个引用时结束作用域，重置、断开或级联卸载时立即使旧绑定失效。
    public func bind<T: ServiceInjectable>(_ value: T) async throws -> ScopedValue<T> {
        try await construct { _ in value }
    }

    /// 在当前管理器的事务中创建一个新对象。包装器从同步构造环境取得所属事务，
    /// 所有异步准备完成才对外发布。请勿在 init 中读取依赖或提前泄露构造结果。
    /// 闭包应就地构造对象。作用域只管理本次构造的包装器，不检查返回值的成员。
    /// 外部预建实例需要补绑时，应显式实现 ServiceInjectable 并使用 bind。
    public func make<T>(_ build: @escaping @MainActor () throws -> T) async throws -> ScopedValue<T>
    {
        try await construct { context in
            try context.checkedBuild(build)
        }
    }

    /// 预建实例和现场创建的根对象使用同一条交付路径。同步钩子可以组合刚解析的字段，
    /// 但返回后必须立即封闭租约。异步准备期间，即便调用方仍持有预建实例也不能提前读。
    private func construct<T>(
        _ build: @escaping @MainActor (InjectionContext) throws -> T
    ) async throws -> ScopedValue<T> {
        let page = ResourceScope(external: T.self)
        let lease = ScopeLease(id: UUID())
        page.lease = lease
        let result = try await serviceRequest(T.self, page: page) { context in
            context.lease = lease
            let value = try build(context)
            try context.finishConstruction(value)
            lease.protectDelivery(in: self)
            if Swift.type(of: value as Any) is AnyClass {
                page.transferRoot(value as AnyObject, deferred: context.hasDeferredBinding)
            }
            return ScopedValue(value: value, lease: lease)
        }
        try Task.checkCancellation()
        guard result.isValid else { throw ModoraError.injectionEnded }
        return result
    }

}
