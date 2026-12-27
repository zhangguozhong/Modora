@MainActor
public protocol ApplicationLifecycle: AnyObject {
    func applicationDidFinishLaunching()
    func applicationWillTerminate()
}

public extension ApplicationLifecycle {
    func applicationDidFinishLaunching() {}

    func applicationWillTerminate() {}
}

@MainActor
public protocol SceneLifecycle: AnyObject {
    func sceneDidConnect(_ context: SceneContext)
    func sceneWillEnterForeground()
    func sceneDidBecomeActive()
    func sceneWillResignActive()
    func sceneDidEnterBackground()
    func sceneDidDisconnect()
}

public extension SceneLifecycle {
    func sceneDidConnect(_ context: SceneContext) {}

    func sceneWillEnterForeground() {}

    func sceneDidBecomeActive() {}

    func sceneWillResignActive() {}

    func sceneDidEnterBackground() {}

    func sceneDidDisconnect() {}
}

/// 表示逻辑导航提交。首帧和动画结束由 UIKit / SwiftUI 页面自行观察。
@MainActor
public protocol SubApplicationLifecycle: AnyObject {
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
