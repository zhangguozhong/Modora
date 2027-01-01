import ModoraCore
import Foundation

extension NavigationHistory {
    /// 仅在页面成功构造且通过进入检查后消费历史，失败时保留可重试的返回目标。
    package mutating func commit(
        _ navigation: ActivationIntent.Navigation,
        previous: ModuleDescriptor?,
        prior: ModulePresentation?,
        route: (any ModuleRoute)?,
        entering: Bool,
        limit: Int,
        retained: PresentationEntry?,
        target: UUID?
    ) {
        if navigation == .pop {
            if let target {
                guard let index = entries.firstIndex(where: { $0.token == target }) else { return }
                entries.removeSubrange(index...)
            } else {
                _ = entries.popLast()
            }
        } else if limit > 0, let prior, let previous,
            entering || route != nil || prior.route != nil
        {
            entries.append(
                Row(
                    (previous, prior.route),
                    retained,
                    token: prior.token,
                    policy: prior.navigationPolicy
                )
            )
            if entries.count > limit {
                entries.removeFirst()
            }
        }
    }
}
