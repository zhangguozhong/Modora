/// 表示逻辑导航提交。首帧和动画结束由 UIKit / SwiftUI 页面自行观察。
@MainActor
public protocol SubApplicationLifecycle: AnyObject {
    /// 正式进入意图。跨应用时在旧应用 willExit 之后执行，拒绝进入请使用 SubApplicationEntryValidating。
    func subAppWillEnter()
    func subAppDidEnter()
    func subAppWillExit()
    func subAppDidExit()
}

public extension SubApplicationLifecycle {
    func subAppWillEnter() {}

    func subAppDidEnter() {}

    func subAppWillExit() {}

    func subAppDidExit() {}
}
