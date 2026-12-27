import ModoraCore
import SwiftUI
import UIKit

// 一个窗口树持有一个运行容器。列表直接读取注册快照，添加业务类无需修改宿主。
@main
struct ModoraDemoApp: App {
    @UIApplicationDelegateAdaptor(DemoDelegate.self)
    private var delegate
    var body: some Scene {
        WindowGroup {
            DemoRoot()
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
    @StateObject
    private var modora = ModoraManager()
    @State
    private var waitingForCleanup = false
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
                        // 这里模拟重新登录。真实工程应在新账号完成认证后才发出 startSession。
                        modora.resetSession()
                        modora.startSession()
                    }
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
                if modora.canGoBack {
                    Button("上一页") {
                        modora.goBack()
                    }.disabled(modora.isPaused)
                }
            }
        }.navigationViewStyle(.stack)
            .modoraLifecycle(modora)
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
                // 只展示当前已创建实例的准备耗时，避免把旧实例的历史值误认为本次导航或首帧耗时。
                if alive, let duration = modora.startupDurations[item.id] {
                    Text(
                        "准备耗时 \((duration * 1000).formatted(.number.precision(.fractionLength(2)))) ms"
                    )
                    .font(.caption2).foregroundColor(.secondary)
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
