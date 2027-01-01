import Foundation
/// 历史仅有一个数据源。默认只存请求与访问令牌，可选附带页面记录。
package struct NavigationHistory {
    package typealias Entry = (ModuleDescriptor, (any ModuleRoute)?)
    package struct Row {
        package let policy: NavigationPolicy
        package let token: UUID
        package let request: Entry
        package var live: PresentationEntry?
        package init(
            _ request: Entry,
            _ live: PresentationEntry?,
            token: UUID,
            policy: NavigationPolicy
        ) {
            self.policy = policy
            self.token = token
            self.request = request
            self.live = live
        }
    }
    package var entries: [Row] = []
    package var isEmpty: Bool {
        entries.isEmpty
    }
    var last: Entry? {
        entries.last?.request
    }
    package mutating func removeAll() {
        entries.removeAll()
    }
    package mutating func removeAll(where predicate: (Entry) -> Bool) {
        entries.removeAll { predicate($0.request) }
    }

}
