import ModoraService
import SwiftUI

/// 服务属于当前窗口。同一个窗口重复打开示例应得到相同的实例，另一个窗口拥有自己的编号。
@Service(scope: .scene)
@MainActor
final class WindowIdentity {
    let id = UUID()
}

/// 示例未注册该可选扩展，页面仍可显示其他内容。
private protocol SubtitleProviding { var subtitle: String { get } }

@MainActor
private final class IdentityModel {
    @Injected
    private var identity: WindowIdentity
    @OptionalInjected
    private var extra: (any SubtitleProviding)?
    @LazyInjected(WindowIdentity.self)
    private var deferred

    func inspect() async throws -> String {
        // 同步操作不发生挂起。先检查来源，以便应对用户在任务开始前重置窗口。
        let first = try $identity.value()
        let title = extra?.subtitle ?? "当前窗口"
        let second = try await deferred.value
        guard first === second else { throw ModoraError.invalidService(WindowIdentity.self) }
        return "\(title) · \(second.id.uuidString)"
    }
}

@MainActor
struct ServiceExample: View {
    let manager: ModoraManager
    @State
    private var message = "首次读取时创建服务"
    @State
    private var request: Task<Void, Never>?

    var body: some View {
        Section("服务注入") {
            Text(message).font(.footnote)
            Button("读取窗口服务") {
                // 新点击和页面离开都撤销旧等待者，避免较慢的请求覆盖新结果。
                request?.cancel()
                request = Task { @MainActor in
                    do {
                        // 宿主提供窗口来源，模型不持有管理器。
                        let model = try manager.withServiceScope { IdentityModel() }
                        let result = try await model.inspect()
                        try Task.checkCancellation()
                        message = result
                    } catch is CancellationError {
                        return
                    } catch {
                        guard !Task.isCancelled else { return }
                        message = error.localizedDescription
                    }
                }
            }
        }
        .onDisappear {
            request?.cancel()
            request = nil
        }
    }
}

#if DEBUG
/// 普通 Swift 替身也可用于 Preview，无需注册宏或改写生产环境的服务。
private struct PreviewSubtitle: SubtitleProviding {
    let subtitle: String
}

/// Preview 独立创建窗口和工厂，不读取当前应用的注册快照，也不影响实际窗口的缓存。
@MainActor
struct ServiceExamplePreview: PreviewProvider {
    static var previews: some View {
        let preview = ModoraManager(
            types: [],
            services: [
                ServiceFactory(WindowIdentity.self, scope: .scene) { WindowIdentity() },
                ServiceFactory((any SubtitleProviding).self, scope: .scene) {
                    PreviewSubtitle(subtitle: "预览窗口")
                }
            ]
        )
        return Form {
            ServiceExample(manager: preview)
        }
    }
}
#endif
