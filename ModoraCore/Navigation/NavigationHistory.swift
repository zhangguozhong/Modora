/// 历史只持有轻量请求，返回时重新从当前路由表验证。不会持有页面、路由器或作用域。
package struct NavigationHistory {
    package typealias Entry = (ModuleDescriptor, (any ModuleRoute)?)
    package var entries: [Entry] = []
    package var isEmpty: Bool {
        entries.isEmpty
    }
    var last: Entry? {
        entries.last
    }
    package mutating func removeAll() {
        entries.removeAll()
    }
    package mutating func removeAll(where predicate: (Entry) -> Bool) {
        entries.removeAll(where: predicate)
    }

}
