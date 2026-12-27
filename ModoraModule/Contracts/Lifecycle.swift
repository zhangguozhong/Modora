import ModoraCore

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

/// 只用于必须在宿主启动回调返回前完成的工作，如注册后台任务。
/// 静态方法无需创建模块实例，不能在此等待异步 prepare 或进行阻塞式 IO。
@MainActor
public protocol ApplicationLaunchRegistration {
    static func registerAtLaunch()
}
