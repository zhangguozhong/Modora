import ModoraCore

extension NavigationHistory {
    /// 仅在页面成功构造且通过进入检查后消费历史，失败时保留可重试的返回目标。
    package mutating func commit(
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
