import Foundation

/// 每次导航创建独立的候选作用域。成功才替换当前页，失败只清理候选资源。
/// 依赖图中的节点仍为入口类型，把页面边与模块边分别保存，避免换页时删掉模块自身的依赖。
@MainActor
final class PageScope {
    /// 外部绑定没有业务模块，按实际类型记录诊断，按作用域 UUID 隔离同类型的多份结果。
    struct Owner {
        let type: Any.Type
        let descriptor: ModuleDescriptor?
        var id: ObjectIdentifier {
            ObjectIdentifier(type)
        }
    }
    let owner: Owner
    // 导航页面不需要独立标识。独立组件只保存弱租约，避免缓存反过来持有返回对象。
    var resolutionID: UUID?
    weak var lease: RouteLease?
    weak var externalRoot: AnyObject?
    var rootKeys: Set<ObjectIdentifier> = []

    /// 页面工厂可直接返回根组件。取出全部别名，不改变其它服务的强缓存语义。
    func transferRoot(_ object: AnyObject, deferred: Bool) {
        // 即使首次构造没有页面工厂，后续延迟工厂也可能直接返回根对象的其他协议别名。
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
    var values: [ObjectIdentifier: Any] = [:]
    var providers: Set<ObjectIdentifier> = []
    var moduleProviders: Set<ObjectIdentifier> = []
    var cleanup: ModuleCleanupActions?

    init(owner: ModuleDescriptor) {
        self.owner = Owner(type: owner.type, descriptor: owner)
    }

    init(external type: Any.Type) {
        owner = Owner(type: type, descriptor: nil)
    }

    func release() {
        lease?.invalidate()
        lease = nil
        cleanup?.release()
        cleanup?.invalidate()
        cleanup = nil
        values.removeAll()
    }
}
