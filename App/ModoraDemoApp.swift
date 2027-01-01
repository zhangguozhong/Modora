import ModoraDeepLink
import ModoraModule
import ModoraRouter
import SwiftUI
import UIKit

// 一个窗口树持有一个运行容器。列表直接读取注册快照，添加业务类无需修改宿主。
@main
struct ModoraDemoApp: App {
    @UIApplicationDelegateAdaptor(DemoDelegate.self)
    private var delegate
    var body: some Scene {
        WindowGroup {
            if #available(iOS 16, *),
                ProcessInfo.processInfo.arguments.contains("--navigation-adapter")
            {
                NavigationExample()
            } else {
                DemoRoot()
            }
        }
    }
}

final class DemoDelegate: UIResponder, UIApplicationDelegate {
    private let adapter = ModoraApplicationAdapter()
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        adapter.didFinishLaunching(application)
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        adapter.willTerminate()
    }

    func applicationSignificantTimeChange(_ application: UIApplication) {
        adapter.significantTimeDidChange()
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        adapter.protectedDataChanged(true)
    }

    func applicationProtectedDataWillBecomeUnavailable(_ application: UIApplication) {
        adapter.protectedDataChanged(false)
    }
}

private struct DemoRoot: View {
    #if DEBUG
    // 仅用于本次窗口内的调试，不记录内存地址或可跨会话追踪的用户标识。
    @State
    private var diagnosticWindow = UUID()
    #endif
    @StateObject
    private var modora = ModoraManager(configuration: Self.navigationConfiguration)

    /// 示例直接沿用宿主历史预算。实际项目可按编辑页的内存占用降低保留数量。
    private static var navigationConfiguration: ModoraConfiguration {
        var configuration = ModoraConfiguration(navigation: .init(timing: .whenActive))
        configuration.navigation.retention = .retained(
            maximumDepth: configuration.navigation.maximumHistoryCount
        )
        return configuration
    }
    @State
    private var waitingForCleanup = false
    @State
    private var showSharedLogin = false
    @State
    private var protectDrafts = false
    // SwiftUI 每次计算 body 都可能重建视图值，解析表只在本窗口收到第一个链接时创建。
    @State
    private var linkResolver: DeepLinkResolver?
    var body: some View {
        NavigationView {
            List {
                if let lastError = modora.lastError {
                    Text(lastError.localizedDescription).foregroundColor(.red)
                }
                if modora.currentPage != nil {
                    Section("当前页面") {
                        ModuleHostView(modora).disabled(modora.isPaused)
                    }
                }
                Section {
                    ForEach(modora.subApps) { item in
                        row(item)
                    }
                } header: {
                    Text(
                        "子应用 \(modora.subApps.count) 个 · 业务模块 \(modora.bizModules.count) 个 · 已创建 \(modora.instances.count) 个"
                    )
                } footer: {
                    Text("打开时自动创建依赖。页面内的按钮可跨模块跳转。")
                }
                Section {
                    Button(modora.isPaused ? "恢复导航" : "暂停导航") {
                        modora.setPaused(!modora.isPaused)
                    }
                    Button("重置登录会话") {
                        // 宿主显式发起两个有序请求。旧会话的销毁回调不能代替新账号启动业务。
                        // 此处模拟重新登录，实际项目应在认证成功后再调用 startSession。
                        modora.resetSession()
                        modora.startSession()
                    }
                    NavigationLink("按需注入示例") {
                        List { ServiceExample(manager: modora) }.navigationTitle("按需注入")
                    }
                    Button("共享登录示例") { showSharedLogin = true }
                    Button("模拟内存警告") {
                        modora.applicationContext.memoryWarning()
                    }
                    Button("销毁全部", role: .destructive) {
                        // 从宿主等待清理。处理者内部等待自身退出会造成死锁。
                        waitingForCleanup = true
                        modora.destroyAllInstances()
                        Task { @MainActor in
                            await modora.waitForCleanup()
                            waitingForCleanup = false
                        }
                    }.disabled(modora.instances.isEmpty || waitingForCleanup)
                    if waitingForCleanup {
                        ProgressView("正在等待业务任务退出")
                    }
                }
                Section("生命周期记录 · 最新在前") {
                    ForEach(modora.logs, id: \.self) { line in
                        Text(line).font(.system(.footnote, design: .monospaced))
                    }
                }
            }
            .navigationTitle("Modora · 魔多拉")
            .toolbar {
                Menu("多级导航") {
                    // 只影响本窗口。多层返回会逐项检查离开的草稿，解除保护后可以重新发起。
                    Button(protectDrafts ? "允许离开草稿" : "阻止离开草稿") {
                        protectDrafts.toggle()
                        if protectDrafts {
                            modora.setBackHandler { !($0.route is NoteDraft) }
                        } else {
                            modora.setBackHandler(nil)
                        }
                    }
                    Button("打开下一份草稿") {
                        let index = modora.retainedPresentations.count + 1
                        modora.open(NoteDraft(title: "草稿 \(index)"))
                    }
                    Button("替换当前草稿") {
                        modora.replace(NoteDraft(title: "新草稿"))
                    }.disabled(modora.currentPage == nil)
                    Button("返回起点") { modora.popToRoot() }.disabled(!modora.canGoBack)
                }
                if modora.canGoBack {
                    Button("上一页") {
                        modora.goBack()
                    }.disabled(modora.isPaused)
                }
            }
        }.navigationViewStyle(.stack)
            .modoraLifecycle(modora)
            .sheet(isPresented: $showSharedLogin) { SharedLoginExample() }
            .onOpenURL { url in
                // 每个窗口独立接收系统交给它的链接，允许来源由宿主 Info.plist 注入。
                guard
                    let sources = Bundle.main.object(forInfoDictionaryKey: "ModoraLinkOrigins")
                        as? [String]
                else { return }
                Task { @MainActor in
                    do {
                        let resolver = try linkResolver ?? DeepLinkResolver(origins: sources)
                        linkResolver = resolver
                        try await modora.open(url, using: resolver)
                    } catch {
                        #if DEBUG
                        print("外部链接未完成")
                        #endif
                    }
                }
            }
            .onAppear {
                #if DEBUG
                // 每个窗口使用自己的管理器。只捕获值类型标识，不持有窗口或页面。
                // 审核拒绝可能发生在事务创建之前，此时只有请求 ID，不能伪造事务。
                let window = diagnosticWindow
                modora.onRequestEvent = { event in
                    print(
                        window,
                        "request",
                        event.id,
                        event.operationID?.uuidString ?? "—",
                        event.succeeded,
                        event.cancelled,
                        event.elapsed
                    )
                }
                // 以 operationID 关联终态。不要输出原始错误、URL、业务参数或登录信息。
                modora.onDiagnosticEvent = { event in
                    print(
                        window,
                        "transaction",
                        event.operationID,
                        event.category,
                        event.phase,
                        event.cancellationReason?.rawValue ?? "—",
                        event.duration
                    )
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
            }
    }

    private func milliseconds(_ duration: TimeInterval) -> String {
        (duration * 1000).formatted(.number.precision(.fractionLength(2)))
    }

    func row(_ item: ModuleDescriptor) -> some View {
        let alive = modora.instances[item.id] != nil
        let disabled = modora.disabledModuleIDs.contains(item.id)
        let current = modora.activeModuleID == item.id
        return HStack(spacing: 12) {
            Image(systemName: item.icon)
                .frame(width: 40, height: 40)
                .foregroundColor(.white)
                .background(
                    current ? Color.teal : Color.indigo,
                    in: RoundedRectangle(cornerRadius: 12)
                )
            VStack(alignment: .leading) {
                Text(item.name).bold()
                // 按模块身份读取最近一次成功启动的三段时间，避免把页面绘制计入初始化。
                if alive, let metrics = modora.startupMetrics[item.id] {
                    Text("启动 \(milliseconds(metrics.totalDuration)) ms")
                        .font(.caption2).foregroundColor(.secondary)
                        .accessibilityHint(
                            "准备 \(milliseconds(metrics.preparationDuration))，创建 \(milliseconds(metrics.creationDuration))，状态同步 \(milliseconds(metrics.lifecycleDuration)) 毫秒"
                        )
                }
                Text(
                    disabled
                        ? "已卸载" : !alive ? "未创建" : modora.isPaused ? "已暂停" : current ? "运行中" : "待命"
                )
                .font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            if disabled {
                Button("启用") {
                    modora.enable(item)
                }
            } else {
                Button("打开") {
                    modora.open(item)
                }.disabled(current || modora.isPaused)
                Menu {
                    Button("仅销毁实例") {
                        modora.destroyInstance(item)
                    }.disabled(!alive)
                    Button("安全卸载") {
                        modora.unload(item)
                    }
                    Button("卸载并回收闲置依赖") {
                        modora.unload(item, policy: .releaseUnused)
                    }
                    Button("级联卸载", role: .destructive) {
                        modora.unload(item, policy: .cascade)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 40, height: 40)
                }.accessibilityLabel("模块管理")
            }
        }.buttonStyle(.borderless).padding(.vertical, 5)
    }
}
