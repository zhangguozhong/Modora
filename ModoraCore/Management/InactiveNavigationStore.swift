import Foundation

/// 每个窗口独占非活动栈。只更新存储并交还待释放的访问，不在修改字典期间调用业务代码。
/// 切换栈时由管理器移交所有权，避免隐藏页与活动页各自持有一份资源。
@MainActor
struct InactiveNavigationStore {
    struct Stack {
        var top: PresentationEntry?
        let standalone: ModuleDescriptor?
        var history: NavigationHistory
        let host: AnyObject
        let nav: any ModuleNavigator
        let cleanup: @MainActor () -> Void
        var pages: [PresentationEntry] {
            history.entries.compactMap(\.live) + (top.map { [$0] } ?? [])
        }
        @MainActor
        func release() {
            cleanup()
            for page in pages.reversed() {
                page.reply?.cancel()
                page.scope?.release()
            }
        }
    }

    private var parked = [ObjectIdentifier: Stack]()
    var pages: [PresentationEntry] { parked.values.flatMap(\.pages) }

    func host(for session: any ModuleNavigator) -> AnyObject? {
        parked.values.first { $0.nav === session }?.host
    }

    mutating func save(_ stack: Stack) {
        parked[ObjectIdentifier(stack.host)] = stack
    }

    mutating func take(_ host: AnyObject) -> Stack? {
        parked.removeValue(forKey: ObjectIdentifier(host))
    }

    /// 先整体摘除，再交回管理器逆序结束各栈页面。回调重入时不可再次取出同一批栈。
    mutating func extract(where matches: (Stack) -> Bool) -> [Stack] {
        let old = parked.filter { matches($0.value) }
        for key in old.keys { parked[key] = nil }
        return Array(old.values)
    }

    /// nil 表示无法证明是保序删除，空数组表示栈已同步且无需回收。
    mutating func trim(
        _ holder: AnyObject,
        keeping ids: [ObjectIdentifier],
        generation: UUID
    ) -> [PresentationEntry]? {
        let key = ObjectIdentifier(holder)
        guard var state = parked[key], let top = state.top,
            top.view.generation == generation,
            state.pages.count == state.history.entries.count + 1,
            top.view.navigationPolicy == .standard,
            state.pages.allSatisfy({ $0.view.navigationPolicy == .standard && $0.receiver == nil })
        else { return nil }
        let keep = Set(ids)
        let physical = state.pages.compactMap {
            $0.view.page.map { ObjectIdentifier($0 as AnyObject) }
        }
        guard !ids.isEmpty, physical.count == state.pages.count, keep.count == ids.count,
            physical.filter(keep.contains) == ids
        else { return nil }
        // 隐藏栈发生原生返回，保留最后仍在物理栈中的原始访问。
        // 此处只迁移同一入口的普通页面，不合成页面、不触发激活。
        if ids.last != physical.last {
            guard physical.starts(with: ids), let next = state.history.entries[ids.count - 1].live,
                next.view.id == top.view.id
            else { return nil }
            let victims = state.pages.dropFirst(ids.count)
            state.history.entries.removeSubrange((ids.count - 1)...)
            state.top = next
            parked[key] = state
            return Array(victims)
        }
        var removed = [PresentationEntry]()
        state.history.entries.removeAll { row in
            guard let entry = row.live, let page = entry.view.page,
                !keep.contains(ObjectIdentifier(page as AnyObject))
            else { return false }
            removed.append(entry)
            return true
        }
        parked[key] = state
        return removed
    }
}
