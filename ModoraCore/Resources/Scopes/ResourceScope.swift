import Foundation

/// 导航、独立路由和外部绑定共用资源作用域，分别持有本次解析的缓存、依赖和清理动作。
/// 作用域依赖与模块自身的依赖分别记录，释放时互不影响。
@MainActor
package final class ResourceScope {
    /// 外部绑定没有业务模块，按实际类型记录诊断，按作用域 UUID 隔离同类型的多份结果。
    package struct Owner {
        let type: Any.Type
        let descriptor: ModuleDescriptor?
        package var id: ObjectIdentifier {
            ObjectIdentifier(type)
        }
    }
    package let owner: Owner
    // 只有登记到 ScopeStore 的作用域才有标识。弱引用租约，避免作用域阻止租约析构。
    package var scopeID: UUID?
    package weak var lease: ScopeLease?
    package weak var externalRoot: AnyObject?
    package var rootKeys: Set<ObjectIdentifier> = []

    /// 根对象的生命周期由调用方管理，移除它的全部强缓存别名，保留其他服务。
    package func transferRoot(_ object: AnyObject, deferred: Bool) {
        // 即使首次构造未命中缓存，后续延迟工厂也可能直接返回根对象的其他协议别名。
        if deferred {
            externalRoot = object
        }
        guard !values.isEmpty else {
            return
        }
        for (key, value) in values where value as AnyObject === object {
            rootKeys.insert(key)
        }
        if !rootKeys.isEmpty && !deferred {
            externalRoot = object
        }
        for key in rootKeys {
            values[key] = nil
        }
    }
    package var values: [ObjectIdentifier: Any] = [:]
    package var providers: Set<ObjectIdentifier> = []
    package var moduleProviders: Set<ObjectIdentifier> = []
    package var cleanup: CleanupActions?

    package init(owner: ModuleDescriptor) {
        self.owner = Owner(type: owner.type, descriptor: owner)
    }

    package init(external type: Any.Type) {
        owner = Owner(type: type, descriptor: nil)
    }

    /// 仅正式发布的子应用页面拥有此回调。先摘除回调再执行，允许清理过程中重入。
    package var endVisit: (@MainActor () -> Void)?
    package func release() {
        let action = endVisit
        endVisit = nil
        action?()
        lease?.invalidate()
        lease = nil
        cleanup?.release()
        cleanup?.invalidate()
        cleanup = nil
        values.removeAll()
    }
}
