/// 表示逻辑导航提交。首帧和动画结束由 UIKit / SwiftUI 页面自行观察。
@MainActor
public protocol SubApplicationLifecycle: AnyObject {
    /// 即将进入当前窗口的逻辑访问周期。正式切换且旧应用最后一次退出时，先通知旧应用 willExit。
    /// 拒绝进入请使用 SubApplicationEntryValidating。保活期间再次访问同一应用不会重复进入。
    func subAppWillEnter()

    /// 逻辑入口已提交，可恢复子应用共享的业务状态。首帧、转场完成与页面可交互性由宿主判断。
    func subAppDidEnter()

    /// 即将结束本窗口的逻辑访问。启用保活后，历史页和隐藏 Tab 仍可能持有访问。
    /// 不要等到此处才暂停扫码、页面播放器等资源，应在页面隐藏或窗口失活时按业务策略暂停。
    func subAppWillExit()

    /// 逻辑访问已结束，可收尾当前访问周期的工作。实例仍可能缓存，其他窗口也可能继续使用共享资源。
    func subAppDidExit()
}

public extension SubApplicationLifecycle {
    func subAppWillEnter() {}

    func subAppDidEnter() {}

    func subAppWillExit() {}

    func subAppDidExit() {}
}
