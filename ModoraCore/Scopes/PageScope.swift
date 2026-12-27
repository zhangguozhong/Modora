import Foundation

/// 每次导航创建独立的候选作用域。成功才替换当前页，失败只清理候选资源。
/// 依赖图中的节点仍为入口类型，把页面边与模块边分别保存，避免换页时删掉模块自身的依赖。
@MainActor
final class PageScope {
    let owner: ModuleDescriptor
    // 导航页面不需要独立标识。独立组件只保存弱租约，避免缓存反过来持有返回对象。
    var resolutionID: UUID?
    weak var lease: RouteLease?
    weak var externalRoot: AnyObject?
    var rootKeys: Set<ObjectIdentifier> = []

    /// 页面工厂可直接返回根组件。取出全部别名，不改变其它服务的强缓存语义。
    func transferRoot(_ object: AnyObject) {
        guard !values.isEmpty else {
            return
        }
        for (key, value) in values where value as AnyObject === object {
            rootKeys.insert(key)
        }
        for key in rootKeys {
            values[key] = nil
        }
        if !rootKeys.isEmpty {
            externalRoot = object
        }
    }
    var values: [ObjectIdentifier: Any] = [:]
    var providers: Set<ObjectIdentifier> = []
    var moduleProviders: Set<ObjectIdentifier> = []
    var cleanup: ModuleCleanupActions?

    init(owner: ModuleDescriptor) {
        self.owner = owner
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
