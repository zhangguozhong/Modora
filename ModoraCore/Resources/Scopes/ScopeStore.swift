import Foundation

/// 每个窗口各有一个反向索引，所有修改都由命令队列在主执行器完成。
/// owner 与服务提供者共用索引，一个对象可以同时具有这两个身份。
@MainActor
package final class ScopeStore {
    package typealias ID = ObjectIdentifier
    private var entries: [UUID: ResourceScope] = [:]
    private var users: [ID: Set<UUID>] = [:]

    deinit {
        // 宿主直接销毁整个窗口管理器时仍须解除根对象关联，防止复用时读到旧绑定。
        let remaining = entries
        if !remaining.isEmpty {
            Task { @MainActor in
                for scope in remaining.values {
                    scope.release()
                }
            }
        }
    }

    package var count: Int {
        entries.count
    }
    package var isEmpty: Bool {
        entries.isEmpty
    }

    subscript(id: UUID) -> ResourceScope? {
        entries[id]
    }

    package func contains(_ scope: ResourceScope?) -> Bool {
        guard let scope, let id = scope.scopeID else {
            return false
        }
        return entries[id] === scope
    }

    func protects(_ module: ID) -> Bool {
        users[module] != nil
    }

    package func insert(_ scope: ResourceScope, id: UUID) {
        scope.scopeID = id
        entries[id] = scope
        if scope.owner.descriptor != nil {
            users[scope.owner.id, default: []].insert(id)
        }
        for key in scope.providers {
            users[key, default: []].insert(id)
        }
    }

    /// 延迟服务完成 prepare 后才发布反向边，失败或过期请求不会污染下一次访问。
    package func add(_ providers: Set<ID>, to scope: ResourceScope) {
        guard let id = scope.scopeID, entries[id] === scope else {
            return
        }
        for key in providers where scope.providers.insert(key).inserted {
            users[key, default: []].insert(id)
        }
    }

    package func consumer(of modules: Set<ID>) -> ResourceScope.Owner? {
        for key in modules {
            if let id = users[key]?.first {
                return entries[id]?.owner
            }
        }
        return nil
    }

    func matching(_ affected: Set<ID>?) -> Set<UUID> {
        guard let affected else {
            return Set(entries.keys)
        }
        var result = Set<UUID>()
        for key in affected {
            if let ids = users[key] {
                result.formUnion(ids)
            }
        }
        return result
    }

    /// 完整批次核对标识集合而非数量。先一次性摘除双向索引，再调用业务清理，
    /// 让回调重入时看到的始终是新集合。重复到达的旧令牌不会清掉同数量的新组件。
    package func release(_ ids: Set<UUID>) {
        guard !ids.isEmpty, !entries.isEmpty else {
            return
        }
        if ids.count == entries.count && entries.keys.allSatisfy(ids.contains) {
            let batch = entries
            entries = [:]
            users = [:]
            for scope in batch.values {
                scope.scopeID = nil
                scope.release()
            }
            return
        }
        if ids.count == 1, let id = ids.first {
            remove(id)?.release()
            return
        }
        // 部分释放只遍历命中的组件和依赖。按提供者集中删除，保留同组的外部消费者。
        var removed: [ResourceScope] = []
        var changes: [ID: Set<UUID>] = [:]
        for id in ids {
            guard let scope = entries.removeValue(forKey: id) else {
                continue
            }
            scope.scopeID = nil
            removed.append(scope)
            if scope.owner.descriptor != nil {
                changes[scope.owner.id, default: []].insert(id)
            }
            for provider in scope.providers {
                changes[provider, default: []].insert(id)
            }
        }
        for (provider, released) in changes {
            users[provider]?.subtract(released)
            if users[provider]?.isEmpty == true {
                users[provider] = nil
            }
        }
        for scope in removed {
            scope.release()
        }
    }

    /// 先摘除索引，再允许清理回调重入。重复的析构、注销、级联通知均安全忽略。
    package func remove(_ id: UUID) -> ResourceScope? {
        guard let scope = entries.removeValue(forKey: id) else {
            return nil
        }
        scope.scopeID = nil
        func unlink(_ key: ID) {
            users[key]?.remove(id)
            if users[key]?.isEmpty == true {
                users[key] = nil
            }
        }
        if scope.owner.descriptor != nil {
            unlink(scope.owner.id)
        }
        for key in scope.providers {
            unlink(key)
        }
        return scope
    }
}
