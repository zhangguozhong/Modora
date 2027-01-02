// 使用公开入口验证自动装配，业务代码无需列举模块类型或按顺序初始化功能包。
import SwiftUI
// 两种包管理方式的完整入口都导出路由和服务。这里保留单一导入，
// 让示例在入口缺少 @RouteProvider 或 @Service 等声明时直接编译失败。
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
/// 同一会话内多次获取同一对象，退出后下一次请求建立新会话缓存。
@Service(scope: .session)
@MainActor
final class GreetingSession {
    let title = "窗口会话已就绪"
}

/// 普通 SwiftUI 子视图直接使用注入属性。每个窗口首次挂载时由构建闭包创建全新的卡片，
/// 直接存储的包装器会在首次求值 body 之前完成绑定。
@MainActor
private struct SessionCard: View {
    let ready: (ObjectIdentifier) -> Void
    @OptionalInjected
    private var session: GreetingSession?
    @LazyInjected(GreetingSession.self)
    private var deferred

    var body: some View {
        if let current = session {
            Text(current.title)
                .task {
                    // 异步读取与同步属性复用相同的会话实例。
                    if let verified = try? await deferred.value, current === verified {
                        ready(ObjectIdentifier(current))
                    }
                }
        }
    }
}

/// 公开欢迎页允许提供无副作用的预览，已有导航器仍只管理自己的展示区段。
struct Welcome: ModuleRoute, NavigationPolicyProviding {
    var navigationPolicy: NavigationPolicy { .standard }
}
struct MakeGreeting: TypedRoute {
    typealias Output = AnyView
}
/// 无依赖操作和页面服务操作可以共用一个路由组，均不创建子应用。
struct ConfirmGreeting: ActionRoute {
    let receive: @MainActor () -> Void
}
struct CheckGreeting: ActionRoute {
    let receive: @MainActor (String) -> Void
}

/// 此窗口只组合 Router 与 Service。页面内复用同一份服务，退出时自动失效。
@Service(Greeting.self, scope: .page)
@MainActor
final class Provider: Greeting {
    let text = "服务已注入"
}

/// 一个路由组对应一条注册记录，无需创建子应用。页面和模型共享本窗口的服务实例。
@RouteProvider
enum WelcomeRoutes {
    @Route
    static func confirm(_ request: ConfirmGreeting) {
        request.receive()
    }

    /// 先注入再擦除类型。AnyView 的最后一份副本释放时结束这次获取的作用域。
    @Route
    static func card(_ request: MakeGreeting, context: RouteContext) throws -> AnyView {
        let model = try context.resolve(GreetingModel.self)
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
        let model = try context.resolve(GreetingModel.self)
        return GreetingPage(model: model)
    }
}

/// 作用域由本次路由访问持有。系统重建视图时仍读取原稿，同一路由再次打开则使用新稿。
@Service(scope: .page)
@MainActor
final class GreetingModel: ObservableObject {
    @Published
    var draft = ""
    // 自动验收区分逻辑提交和真实内容挂载。仅记录本次访问，不持有视图。
    var mounted = false
    let request = DemoRequest()
    @Injected
    private var service: any Greeting

    func matches(_ other: any Greeting) -> Bool {
        service === other
    }
}

/// 仅模拟器验收使用。SwiftUI 的 onAppear 早于原生转场结束，不能据此立刻模拟下一次返回。
/// 使用当前视图自己的控制器信号，无需查找全局窗口，也不会代理或修改宿主导航控制器。
@MainActor
private struct DemoAppearance: UIViewControllerRepresentable {
    let update: (Bool) -> Void
    final class Observer: UIViewController {
        var update: ((Bool) -> Void)?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            update?(true)
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            update?(false)
        }
    }

    func makeUIViewController(context: Context) -> Observer {
        let observer = Observer()
        observer.update = update
        observer.view.isUserInteractionEnabled = false
        observer.view.backgroundColor = .clear
        return observer
    }
    func updateUIViewController(_ controller: Observer, context: Context) {
        controller.update = update
    }
}

@MainActor
struct GreetingPage: View {
    @ObservedObject
    var model: GreetingModel
    @Injected
    private var service: any Greeting

    @Environment(\.modoraRouter)
    private var router
    @Environment(\.scenePhase)
    private var phase
    @State
    private var visible = false
    // 用状态演示相机启停，不访问硬件。页面仍在历史中时也可能不可见。
    private var capturing: Bool { visible && phase == .active }

    var sharesService: Bool {
        model.matches(service)
    }

    var body: some View {
        // 转场期间 SwiftUI 仍可能求值上一页。已退出的页面不再读取已失效的服务。
        if let greeting = try? $service.value() {
            VStack {
                Text(greeting.text)
                TextField("本次访问的草稿", text: $model.draft)
                Text(capturing ? "模拟采集中" : "采集已暂停")
                if let router {
                    RequestControls(request: model.request, router: router)
                }
            }
            .background {
                if ProcessInfo.processInfo.arguments.contains("--verify-modora") {
                    DemoAppearance { model.mounted = $0 }
                }
            }
            .onAppear { visible = true }
            .onDisappear {
                visible = false
                model.request.disappear()
            }
        }
    }
}

/// 只让操作区域观察请求变化。控制器或视图重建时，状态仍归本次页面访问所有。
@MainActor
private struct RequestControls: View {
    @ObservedObject
    var request: DemoRequest
    let router: ModuleRouter

    var body: some View {
        VStack {
            if request.state.isBusy {
                ProgressView("请求中…")
                Button("取消请求") { request.cancel() }
            } else if request.state == .failed {
                Text("请求失败，请重试").foregroundColor(.red)
            }
            HStack {
                Button(request.state == .failed ? "重试" : "模拟请求后打开新页") {
                    request.start(Welcome(), router: router)
                }
                Button("模拟失败") {
                    request.start(Welcome(), router: router, simulateFailure: true)
                }
            }
            .disabled(request.state.isBusy)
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
    // 每个窗口保留自己的路径。存储对象不反向持有适配器，以免读写闭包形成循环引用。
    private final class PathStore { var values: [UUID] = [] }
    @StateObject
    private var path: SwiftUINavigationAdapter<UUID>
    init() {
        let storage = PathStore()
        let adapter = SwiftUINavigationAdapter<UUID>(
            read: { storage.values },
            write: { storage.values = $0 },
            embed: { $0 },
            extract: { $0 }
        )
        _path = StateObject(wrappedValue: adapter)
        _modora = StateObject(wrappedValue: Self.makeManager(adapter))
    }

    private let verifying = ProcessInfo.processInfo.arguments.contains("--verify-modora")
    // 集成检查只记录服务身份，不额外延长服务生命周期。
    @State
    private var cardSession: ObjectIdentifier?
    @State
    private var homeVisible = false

    // 每个 WindowGroup 窗口各自创建并持有管理器。子视图只观察该窗口已注入的导航器。
    @StateObject
    private var modora: ModoraManager
    private static func makeManager(_ adapter: SwiftUINavigationAdapter<UUID>) -> ModoraManager {
        // 窗口独享导航策略。集成测试另用无窗口管理器验证跨窗口请求不会改变当前页面。
        var configuration = ModoraConfiguration()
        configuration.navigation.timing = .automatic
        // 仅系统栈适配器采用跨子应用保活，业务页面继续使用原生导航。
        configuration.navigation.retainsSubApplications = true
        configuration.navigation.retention = .retained(
            maximumDepth: configuration.navigation.maximumHistoryCount
        )
        if #available(iOS 16, *), ProcessInfo.processInfo.arguments.contains("--navigation-adapter")
        {
            let m = ModoraManager(configuration: configuration, navigator: adapter.session)
            adapter.attach(m)
            return m
        }
        if ProcessInfo.processInfo.arguments.contains("--default-container") {
            return ModoraManager(configuration: configuration)
        }
        return ModoraManager(configuration: configuration, navigator: WindowNavigator())
    }

    @ViewBuilder
    private var windowContent: some View {
        if #available(iOS 16, *), modora.navigator === path.session {
            NavigationStack(path: path.binding) {
                content
                    .background {
                        if verifying { DemoAppearance { homeVisible = $0 } }
                    }
                    .navigationDestination(for: UUID.self) { id in
                        ModoraPageView(modora, id: id).id(id).navigationBarBackButtonHidden(
                            path.controlled
                        )
                    }
            }
        } else {
            content
        }
    }

    private var content: some View {
        VStack(spacing: 24) {
            Text("Modora · SwiftUI")
                .font(.largeTitle.bold())
            Text("已发现 \(modora.routeProviders.count) 个路由组 · \(modora.instances.count) 个模块实例")
                .foregroundStyle(.secondary)
            ModoraInjectedView {
                SessionCard { cardSession = $0 }
            }
            if modora.activeModuleID == nil {
                Label("页面已卸载", systemImage: "pause.circle")
            } else {
                Group {
                    if let navigator = modora.navigator as? WindowNavigator {
                        WindowPage(navigator: navigator)
                    } else if modora.navigator == nil {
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
    }

    // 任务和窗口生命周期属于稳定根节点。被覆盖的首页在返回时可能多次出现，
    // 不能因此重新启动验证、重开路由或再次创建窗口服务。
    var body: some View {
        windowContent
            .modoraInjection(modora)
            .modoraLifecycle(modora)
            .task(id: verifying ? cardSession : nil) {
                // 等到卡片实际展示后再校验，确保覆盖环境传递、异步构建和首次渲染。
                guard !verifying || cardSession != nil else { return }
                // 每个窗口单独安装诊断回调。示例仅记录原因分类，不输出业务错误、路由参数或用户信息。
                // 仅在调试构建观察异常。不要在回调中强捕获管理器，也不要上报用户参数。
                #if DEBUG
                modora.onDiagnosticEvent = { event in
                    if let reason = event.cancellationReason {
                        print(
                            event.operationID,
                            event.category,
                            event.phase,
                            reason,
                            event.duration
                        )
                    }
                }
                #endif
                modora.onEntryValidationFailure = { _, reason in
                    #if DEBUG
                    switch reason {
                    case .timedOut: print("进入校验超时")
                    case .busy: print("上次校验尚未退出")
                    case .cancelled: print("已取消进入校验")
                    case .rejected: print("业务拒绝进入")
                    @unknown default: break
                    }
                    #endif
                }
                guard verifying, let cardSession else {
                    modora.open(Welcome())
                    return
                }
                do {
                    let localSession = try await modora.service(GreetingSession.self)
                    precondition(ObjectIdentifier(localSession) == cardSession)
                    // 使用独立窗口先执行冷操作，确保没有页面预先准备服务，操作本身不会发布导航。
                    let cold = ModoraManager()
                    let previous = try await cold.service(GreetingSession.self)
                    let cached = try await cold.service(GreetingSession.self)
                    precondition(previous === cached && previous !== localSession)
                    // 重置由宿主提交。等待旧会话的处理者及清理动作退出后再验证新缓存。
                    cold.resetSession()
                    await cold.waitForCleanup()
                    let current = try await cold.service(GreetingSession.self)
                    precondition(previous !== current)
                    var count = 0
                    try await cold.perform(
                        ConfirmGreeting {
                            count += 1
                        }
                    )
                    precondition(count == 1 && cold.instances.isEmpty)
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
                    precondition(
                        modora.sceneConnectionState.isConnected && modora.canOpen(Welcome())
                    )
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
                precondition(modora.instances.isEmpty && modora.bizModules.isEmpty)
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
                // 使用真实页面模型，验证未启动、连续点击、取消后立即重试及失败恢复。
                guard let page = modora.currentPage as? GreetingPage,
                    let router = modora.currentRouter
                else {
                    preconditionFailure("欢迎页未就绪")
                }
                // 验收只在真实页面可交互后模拟下一次点击。导航回执不代表系统动画已完成。
                @MainActor
                func waitForContent(_ model: GreetingModel?) async {
                    guard modora.navigator === path.session else { return }
                    for _ in 0..<200 {
                        if let model {
                            if model.mounted && !homeVisible { return }
                        } else if homeVisible {
                            return
                        }
                        try? await Task.sleep(nanoseconds: 10_000_000)
                    }
                    FileHandle.standardOutput.write(
                        Data(
                            "mount failed: home=\(homeVisible) expectedHome=\(model == nil) active=\(modora.presentationID != nil) depth=\(path.path.count) cancelled=\(Task.isCancelled)\n"
                                .utf8
                        )
                    )
                    preconditionFailure("系统未显示预期内容")
                }
                await waitForContent(page.model)
                let request = page.model.request
                request.start(Welcome(), router: nil)
                precondition(request.state == .idle && request.pending == nil)
                // 逻辑提交与系统栈完成挂载可能跨帧。仅自动验收等待首次可交互，业务按钮不自动重放。
                for _ in 0..<100 where request.pending == nil {
                    request.start(Welcome(), router: router)
                    if request.pending == nil {
                        precondition(request.state == .idle)
                        try? await Task.sleep(nanoseconds: 10_000_000)
                    }
                }
                // 在主线程让出执行权前，模拟框架取消尚未执行闭包的任务。无需页面主动清理。
                guard let early = request.pending else { preconditionFailure("窗口未允许交互") }
                early.cancel()
                await early.value
                for _ in 0..<100 where request.pending != nil { await Task.yield() }
                precondition(request.pending == nil && request.state == .idle)
                request.start(Welcome(), router: router)
                guard let first = request.pending else { preconditionFailure() }
                request.start(Welcome(), router: router)
                precondition(request.state.isBusy && request.pending == first)
                request.cancel()
                precondition(first.isCancelled && request.state == .idle)
                request.start(Welcome(), router: router, simulateFailure: true)
                guard let retry = request.pending else { preconditionFailure() }
                await first.value
                precondition(request.state.isBusy && request.pending == retry)
                await retry.value
                precondition(request.state == .failed && request.pending == nil)
                // 从正在交互的页面重试，验证网络成功后的实际导航与受管任务自取消。
                // 与下方卸载、重新启用的独立验收分开，避免把逻辑交付当作转场动画结束。
                if modora.navigator === path.session {
                    guard let initial = modora.presentationID else { preconditionFailure() }
                    request.start(Welcome(), router: router)
                    guard let submission = request.pending else { preconditionFailure() }
                    await submission.value
                    await modora.waitUntilIdle()
                    for _ in 0..<100 where request.pending != nil { await Task.yield() }
                    precondition(request.state == .idle && request.pending == nil)
                    precondition(modora.presentationID != nil && modora.presentationID != initial)
                    precondition(path.path.last == modora.presentationID)
                    guard let detail = modora.currentPage as? GreetingPage else {
                        preconditionFailure()
                    }
                    await waitForContent(detail.model)
                    modora.goBack()
                    await modora.waitUntilIdle()
                    precondition(modora.presentationID == initial && path.path.last == initial)
                    precondition((modora.currentPage as? GreetingPage)?.model === page.model)
                    await waitForContent(page.model)
                }
                request.start(Welcome(), router: router)
                guard let leaving = request.pending else { preconditionFailure() }
                modora.unload(target, policy: .releaseUnused)
                await leaving.value
                for _ in 0..<100 where request.state.isBusy { await Task.yield() }
                precondition(
                    leaving.isCancelled && request.state == .idle && request.pending == nil
                )
                await modora.waitUntilIdle()
                precondition(
                    modora.instances.isEmpty && modora.disabledModuleIDs.contains(target.id)
                )
                precondition(navigator?.current == nil && path.path.isEmpty)
                await waitForContent(nil)
                modora.enable(target)
                // 等待这一次导航提交，避免误用整个窗口的空闲状态判定请求是否成功。
                do {
                    // 等待启用命令更新目录，再校验实际注册的显式构造依赖。
                    await modora.waitUntilIdle()
                    try modora.validateServiceGraph()
                    let token = try await modora.openAndWait(Welcome())
                    precondition(token == modora.presentationID)
                } catch {
                    preconditionFailure("示例重新打开失败")
                }
                precondition(modora.activeModuleID == target.id)
                if let navigator {
                    precondition(navigator.current?.token == modora.presentationID)
                }
                if modora.navigator === path.session {
                    precondition(path.path.last == modora.presentationID && path.path.count == 1)
                    guard let reopened = modora.currentPage as? GreetingPage else {
                        preconditionFailure()
                    }
                    await waitForContent(reopened.model)
                }
                // 只有验收启动分支会导出真实链接后的声明名。按行输出，避免混入系统日志。
                let snapshot = ModoraTypeRegistry.snapshot
                precondition(snapshot.issues.isEmpty)
                for name in snapshot.registrationNames {
                    FileHandle.standardOutput.write(Data("MODORA_REGISTRATION \(name)\n".utf8))
                }
                FileHandle.standardOutput.write(Data("PASS: Modora Swift 5\n".utf8))
            }
    }
}
