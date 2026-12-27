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

// 两套接入示例共用同一份代码。服务提供者仅声明协议，容器在请求到来时创建实例。
@BizModule
final class Provider: BizModule, Greeting {
    static var provides: [Any.Type] {
        [Greeting.self]
    }
    let text = "服务已注入"
}

// 访问 Welcome 路由会触发依赖解析，先准备提供者，再准备并展示当前模块。
@SubApp
final class Screen: SubApplication {
    private var service: Greeting?
    func inject(_ services: InjectionContext) throws {
        service = try services.resolve(Greeting.self)
    }
    static var destinations: [ModuleDestination] {
        [
            ModuleDestination(Welcome.self) { (module: Screen, _, _) in
                Text(module.service?.text ?? "Missing dependency")
            }
        ]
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

private struct ExampleRoot: View {
    @StateObject
    private var modora = ModoraManager()
    var body: some View {
        VStack(spacing: 24) {
            Text("Modora · SwiftUI")
                .font(.largeTitle.bold())
            Text("已发现 \(modora.modules.count) 个模块 · \(modora.instances.count) 个实例")
                .foregroundStyle(.secondary)
            if modora.activeModuleID == nil {
                Label("页面已卸载", systemImage: "pause.circle")
            } else {
                ModuleHostView(modora)
                    .font(.headline)
            }
            // 保留入口描述，卸载页面及无其他消费者的依赖，下一次打开重新注入。
            if let entry = modora.descriptor(for: Screen.self) {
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
            modora.open(Welcome())
            guard ProcessInfo.processInfo.arguments.contains("--verify-modora") else {
                return
            }
            await modora.waitUntilIdle()
            precondition(modora.activeModuleID == ObjectIdentifier(Screen.self))
            precondition(modora.instances.count == modora.modules.count)
            guard
                let target = modora.modules.first(where: {
                    $0.type == Screen.self
                })
            else {
                preconditionFailure("No registered screen")
            }
            modora.unload(target, policy: .releaseUnused)
            await modora.waitUntilIdle()
            precondition(
                modora.instances.isEmpty && modora.disabledModuleIDs.contains(target.id)
            )
            modora.enable(target)
            modora.open(Welcome())
            await modora.waitUntilIdle()
            precondition(modora.activeModuleID == target.id)
            FileHandle.standardOutput.write(Data("PASS: Modora Swift 5\n".utf8))
        }
    }
}
