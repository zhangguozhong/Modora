import ModoraCore
import ModoraService
import SwiftUI

private struct InjectionManagerKey: EnvironmentKey {
    static let defaultValue: ModoraManager? = nil
}

extension EnvironmentValues {
    fileprivate var injectionManager: ModoraManager? {
        get { self[InjectionManagerKey.self] }
        set { self[InjectionManagerKey.self] = newValue }
    }
}

public extension View {
    /// 安装在窗口根视图。嵌套安装时，构建边界使用离自己最近的管理器。
    /// 这里仅传递管理器，不启动模块，也不改变宿主已有的生命周期转发方式。
    @MainActor
    func modoraInjection(_ manager: ModoraManager) -> some View {
        environment(\.injectionManager, manager)
    }
}

/// 在首次计算业务视图的 body 前，在当前窗口事务内构建并准备服务。
/// 每次调用构建闭包都应创建一个新的具体视图，不要捕获已经构造的视图副本，
/// 请在闭包内完成初始化。引用类型的包装器会随值复制而共享。
///
///     ModoraInjectedView { AccountCard() }
///         .modoraInjection(modora)
///
/// 构建结果随 SwiftUI 身份保留。输入变化需要重新构建时，给边界附加 .id(input)。
/// 会话切换或更换管理器时自动重建。异步回调和退出动画中请用 try $service.value()。
@MainActor
public struct ModoraInjectedView<Content: View>: View {
    @Environment(\.injectionManager)
    private var manager
    private let build: @MainActor () throws -> Content
    private let loading: @MainActor () -> AnyView
    private let failure: @MainActor (Error) -> AnyView

    public init(_ build: @escaping @MainActor () throws -> Content) {
        self.init(loading: { ProgressView() }, failure: { _ in Text("服务注入失败") }, content: build)
    }

    /// 占位视图不参与注入，缺少环境管理器时也会调用失败闭包。
    public init<Loading: View, Failure: View>(
        @ViewBuilder loading: @escaping @MainActor () -> Loading,
        @ViewBuilder failure: @escaping @MainActor (Error) -> Failure,
        content: @escaping @MainActor () throws -> Content
    ) {
        self.loading = { AnyView(loading()) }
        self.failure = { AnyView(failure($0)) }
        build = content
    }

    public var body: some View {
        if let manager {
            InjectionHost(manager: manager, configuration: self)
        } else {
            failure(InjectionError.missingManager)
        }
    }

    public enum InjectionError: Error {
        case missingManager
    }

    /// 只在构建边界内观察管理器，避免无关状态变化导致整个窗口根节点重新安装环境。
    /// 将 .id 放在 StateObject 的外侧，换窗后首帧就丢弃旧视图和其中的局部状态。
    @MainActor
    private struct InjectionHost: View {
        @ObservedObject
        var manager: ModoraManager
        let configuration: ModoraInjectedView

        var body: some View {
            let identity = InjectionIdentity(manager)
            LoadedContent(manager: manager, identity: identity, configuration: configuration)
                .id(identity)
        }
    }

    @MainActor
    private struct LoadedContent: View {
        // 定向卸载不会变更身份，内容节点也要观察管理器以便重新检查租约。
        @ObservedObject
        var manager: ModoraManager
        let identity: InjectionIdentity
        let configuration: ModoraInjectedView
        @StateObject
        private var state = InjectionLoad<Content>()

        var body: some View {
            // 任务挂在稳定容器上，加载占位即使是 EmptyView 也不会跳过构建。
            ZStack {
                switch state.result {
                case .success(let scoped):
                    // 定向卸载可能只结束当前租约，不会切换整个窗口的代次。
                    if scoped.isValid, identity == InjectionIdentity(manager) {
                        scoped.value
                    } else {
                        configuration.failure(ModoraError.injectionEnded)
                    }
                case .failure(let error):
                    configuration.failure(error)
                case nil:
                    configuration.loading()
                }
            }
            .task {
                await state.load(manager, identity: identity, build: configuration.build)
            }
        }
    }
}

struct InjectionIdentity: Hashable {
    private let window: ObjectIdentifier
    private let generation: UUID
    private let disconnected: Bool

    @MainActor
    init(_ manager: ModoraManager) {
        window = ObjectIdentifier(manager)
        generation = manager.contextGeneration
        disconnected = manager.sceneConnectionState == .disconnected
    }
}

/// 每个挂载点独立持有租约。同一视图暂时消失再出现时，已完成的构建仍可复用。
@MainActor
final class InjectionLoad<Content>: ObservableObject {
    @Published
    private(set) var result: Result<ScopedValue<Content>, Error>?

    func load(
        _ manager: ModoraManager,
        identity: InjectionIdentity,
        build: @escaping @MainActor () throws -> Content
    ) async {
        guard result == nil, !Task.isCancelled, identity == InjectionIdentity(manager) else {
            return
        }
        let outcome: Result<ScopedValue<Content>, Error>
        do {
            outcome = .success(try await manager.make(build))
        } catch {
            outcome = .failure(error)
        }
        // 构建可能跨越重置或页面离开。丢弃迟到的成功和失败，取消后重新出现可再次尝试。
        guard !Task.isCancelled, identity == InjectionIdentity(manager) else { return }
        result = outcome
    }
}
