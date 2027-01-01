import Combine
import Foundation
#if MODORA_NATIVE_PACKAGE
import ModoraUIKit
#else
import Modora
#endif

/// 每个欢迎页独享一次交互状态。只在示例中模拟网络延迟，不读取硬件或访问网络。
@MainActor
final class DemoRequest: ObservableObject {
    enum State: Equatable {
        // 排队时立即锁住提交按钮，进入受管闭包后才真正发起模拟请求。
        case idle, starting, loading, failed

        var isBusy: Bool { self == .starting || self == .loading }
    }

    @Published
    private(set) var state = State.idle
    private(set) var pending: Task<Void, Never>?

    /// 在点击时绑定页面来源。按钮禁用只负责视觉反馈，同一轮事件的重复调用仍在这里拦截。
    func start<R: ModuleRoute>(_ route: R, router: ModuleRouter?, simulateFailure: Bool = false) {
        guard pending == nil else { return }
        guard
            let task = router?.task({ [weak self] in
                self?.state = .loading
                do {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    if simulateFailure { throw URLError(.timedOut) }
                    try Task.checkCancellation()
                    router?.open(route)
                } catch {
                    // 主动取消和页面离开无需报错。旧任务取消后不得覆盖新一轮提示。
                    guard !Task.isCancelled else { return }
                    self?.finish(.failed)
                }
            })
        else {
            // 页面已失效或被覆盖时，闭包不会启动，不能依赖闭包里的 defer。
            state = .idle
            return
        }
        pending = task
        state = .starting

        // 框架可能在闭包执行前取消任务。外部等待只负责收尾，不执行导航，也不强持有页面。
        Task { [weak self] in
            await task.value
            guard let self, self.pending == task else { return }
            self.finish(.idle)
        }
    }

    /// 主动取消与页面离开立即恢复交互。允许用户马上重试，不必等旧任务退出。
    func cancel() {
        pending?.cancel()
        finish(.idle)
    }

    private func finish(_ result: State) {
        pending = nil
        state = result
    }
}
