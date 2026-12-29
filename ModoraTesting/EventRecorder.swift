/// 收集值类型事件。可将 record 传给审核观察器，测试辅助产品无需链接 Router。
/// 断言后调用 drain，避免跨用例共享记录。
@MainActor
public final class EventRecorder<Event: Sendable> {
    public private(set) var events: [Event] = []
    public init() {}
    public func record(_ event: Event) { events.append(event) }
    public func drain() -> [Event] {
        defer { events.removeAll(keepingCapacity: true) }
        return events
    }
}
