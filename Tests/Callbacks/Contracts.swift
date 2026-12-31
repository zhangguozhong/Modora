// 独立编译公开契约和业务调用方，防止 @testable 或同一模块掩盖访问控制问题。
import ModoraRouter
public struct Single: CallbackRoute, CoalescingRoute {
    public typealias Callbacks = (String) -> Void
    public var coalescingKey: AnyHashable { 1 }
    public init() {}
}
public struct Multi: CallbackRoute {
    public struct Callbacks {
        public var change: ((String?) -> Void)?
        public var refresh: (() -> Void)?
        public init(change: ((String?) -> Void)? = nil, refresh: (() -> Void)? = nil) {
            self.change = change
            self.refresh = refresh
        }
    }
    public init() {}
}
public struct Events: CallbackRoute {
    public enum Event {
        case done(Int)
        case failed
    }
    public typealias Callbacks = (Event) -> Void
    public init() {}
}
