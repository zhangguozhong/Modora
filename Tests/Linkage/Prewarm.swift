import ModoraModule

final class App: SubApplication {
    static var launchPolicy: ModuleLaunchPolicy {
        .applicationLaunch
    }
}

@main
struct Client {
    @MainActor
    static func main() async {
        // 显式传入类型，启动只经过生命周期回调，不用宏或 open 引入模块实现。
        let context = ApplicationContext()
        let manager = ModoraManager(types: [App.self], applicationContext: context)
        context.didFinishLaunching(in: manager)
        await manager.waitUntilIdle()
        precondition(manager.configurationIssues.isEmpty && manager.lastError == nil)
        precondition(manager.instances[ObjectIdentifier(App.self)] is App)
    }
}
