/// 历史只持有轻量请求，返回时重新从当前路由表验证。不会持有页面、路由器或作用域。
struct NavigationHistory {
    typealias Entry = (ModuleDescriptor, (any ModuleRoute)?)
    private var entries: [Entry] = []
    var isEmpty: Bool {
        entries.isEmpty
    }
    var last: Entry? {
        entries.last
    }
    mutating func removeAll() {
        entries.removeAll()
    }
    mutating func removeAll(where predicate: (Entry) -> Bool) {
        entries.removeAll(where: predicate)
    }

    /// 仅在页面成功构造且通过进入检查后消费历史，失败时保留可重试的返回目标。
    mutating func commit(
        _ navigation: ActivationIntent.Navigation,
        previous: ModuleDescriptor?,
        prior: ModulePresentation?,
        route: (any ModuleRoute)?,
        entering: Bool,
        limit: Int
    ) {
        if navigation == .pop {
            _ = entries.popLast()
        } else if limit > 0, let prior, let previous,
            entering || route != nil || prior.route != nil
        {
            entries.append((previous, prior.route))
            if entries.count > limit {
                entries.removeFirst()
            }
        }
    }
}
