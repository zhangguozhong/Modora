import SwiftUI
import Modora

#if swift(>=6.0) || !swift(>=5.0)
#error("This compatibility sample requires SWIFT_VERSION = 5.0")
#endif

@MainActor
protocol Greeting: AnyObject {
    var text: String {
        get
    }
}
struct Welcome: ModuleRoute {}
struct MakeGreeting: TypedRoute {
    typealias Output = AnyView
}
struct CheckGreeting: ActionRoute {
    let receive: @MainActor (String) -> Void
}

// 两套接入示例共用同一份代码。服务提供者仅声明协议，容器在请求到来时创建实例。
@BizModule
final class Provider: BizModule, Greeting {
    static var provides: [Any.Type] {
        [Greeting.self]
    }
    private(set) var text = ""
    func prepare() async throws {
        text = "服务已注入"
    }
}

/// 一个路由组对应一条注册记录，无需创建子应用。页面和模型共享本窗口的服务实例。
@RouteProvider
enum WelcomeRoutes {
    /// 先注入再擦除类型。AnyView 的最后一份副本释放时结束这次获取的作用域。
    @Route
    static func card(_ request: MakeGreeting, context: RouteContext) throws -> AnyView {
        let model = try context.bind(GreetingModel())
        let page = GreetingPage(model: model)
        let result = try context.view(page)
        assert(page.sharesService)
        return result
    }

    @Route
    static func check(_ request: CheckGreeting, context: RouteContext) throws {
        let source = try context.resolve(Greeting.self)
        request.receive(source.text)
    }

    @Route
    static func welcome(_ request: Welcome, context: RouteContext) throws -> GreetingPage {
        let model = try context.bind(GreetingModel())
        return GreetingPage(model: model)
    }
}

@Injectable
@MainActor
final class GreetingModel {
    @Injected
    private var service: any Greeting

    func matches(_ other: any Greeting) -> Bool {
        service === other
    }
}

@Injectable
@MainActor
struct GreetingPage: View {
    let model: GreetingModel
    @Injected
    private var service: any Greeting

    var sharesService: Bool {
        model.matches(service)
    }

    var body: some View {
        // 转场期间 SwiftUI 仍可能求值上一页。已退出的页面不再读取已失效的服务。
        if let greeting = try? $service.value() {
            Text(greeting.text)
        }
    }
}

@main
struct ModoraExampleApp: App {
    var body: some Scene {
        WindowGroup {
            ExampleRoot()
        }
    }
}

/// 导航状态归当前窗口所有。若项目已有路径、弹窗或标签状态，在此更新即可。
@MainActor
private final class WindowNavigator: ObservableObject, ModuleNavigator {
    @Published
    private(set) var current: ModulePresentation?

    func navigate(_ change: ModuleNavigation) {
        // 界面只展示一页，打开和返回都直接替换快照。清理时赋值为 nil，移除对旧页面的引用。
        current = change.presentation
    }
}

/// 只把业务返回的 SwiftUI 视图放入宿主布局，卸载时释放原有视图及其状态。
@MainActor
private struct WindowPage: View {
    @ObservedObject
    var navigator: WindowNavigator

    var body: some View {
        if let view = navigator.current?.page as? any View {
            // 在宿主布局的边界统一视图类型。用访问令牌区分同一业务入口的多次打开。
            AnyView(view)
                .environment(\.modoraRouter, navigator.current?.router)
                .id(navigator.current?.token)
        }
    }
}

@MainActor
private struct ExampleRoot: View {
    // 每个 WindowGroup 窗口各自创建并持有管理器。子视图只观察该窗口已注入的导航器。
    @StateObject
    private var modora: ModoraManager = {
        if ProcessInfo.processInfo.arguments.contains("--default-container") {
            return ModoraManager()
        }
        return ModoraManager(navigator: WindowNavigator())
    }()

    var body: some View {
        VStack(spacing: 24) {
            Text("Modora · SwiftUI")
                .font(.largeTitle.bold())
            Text("已发现 \(modora.modules.count) 个模块 · \(modora.instances.count) 个实例")
                .foregroundStyle(.secondary)
            if modora.activeModuleID == nil {
                Label("页面已卸载", systemImage: "pause.circle")
            } else {
                Group {
                    if let navigator = modora.navigator as? WindowNavigator {
                        WindowPage(navigator: navigator)
                    } else {
                        ModuleHostView(modora)
                    }
                }
                .font(.headline)
            }
            // 保留入口描述，卸载页面及无其他消费者的依赖，下一次打开重新注入。
            if let entry = modora.descriptor(for: WelcomeRoutes.self) {
                Button("卸载页面和服务") {
                    modora.unload(entry, policy: .releaseUnused)
                }
                .disabled(modora.activeModuleID == nil)
                Button("通过路由打开") {
                    modora.enable(entry)
                    modora.open(Welcome())
                }
                .buttonStyle(.borderedProminent)
                .disabled(modora.activeModuleID != nil)
            }
            if let lastError = modora.lastError {
                Text(lastError.localizedDescription)
                    .foregroundStyle(.red)
            }
        }
        .padding()
        .modoraLifecycle(modora)
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--verify-modora") else {
                modora.open(Welcome())
                return
            }
            do {
                // 使用独立窗口先执行冷操作，确保没有页面预先准备服务，操作本身不会发布导航。
                let cold = ModoraManager()
                var message: String?
                try await cold.perform(
                    CheckGreeting {
                        message = $0
                    }
                )
                precondition(message?.isEmpty == false && cold.presentationID == nil)
                // 跨窗口的操作不应把其他窗口的页面发布给当前导航器。
                precondition(modora.presentationID == nil)
                modora.open(Welcome())
                await modora.waitUntilIdle()
                let token = modora.presentationID
                precondition(modora.canOpen(Welcome()))
                let component = try await modora.resolve(MakeGreeting())
                withExtendedLifetime(component) {
                    precondition(modora.presentationID == token)
                }
            } catch {
                preconditionFailure(error.localizedDescription)
            }
            await Task.yield()
            await modora.waitUntilIdle()
            precondition(modora.subApps.isEmpty)
            precondition((modora.currentPage as? GreetingPage)?.sharesService == true)
            precondition(modora.instances.count == modora.modules.count)
            guard
                let target = modora.descriptor(for: WelcomeRoutes.self)
            else {
                preconditionFailure("No registered screen")
            }
            let navigator = modora.navigator as? WindowNavigator
            if let navigator {
                precondition(navigator.current?.token == modora.presentationID)
                precondition(navigator.current?.page is GreetingPage)
            }
            modora.unload(target, policy: .releaseUnused)
            await modora.waitUntilIdle()
            precondition(
                modora.instances.isEmpty && modora.disabledModuleIDs.contains(target.id)
            )
            precondition(navigator?.current == nil)
            modora.enable(target)
            modora.open(Welcome())
            await modora.waitUntilIdle()
            precondition(modora.activeModuleID == target.id)
            if let navigator {
                precondition(navigator.current?.token == modora.presentationID)
            }
            FileHandle.standardOutput.write(Data("PASS: Modora Swift 5\n".utf8))
        }
    }
}
