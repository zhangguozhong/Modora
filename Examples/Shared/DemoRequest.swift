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
        case idle, starting, loading, navigating, failed

        var isBusy: Bool { self == .starting || self == .loading || self == .navigating }
    }

    @Published
    private(set) var state = State.idle
    private(set) var pending: Task<Void, Never>?

    /// 在点击时绑定页面来源。按钮禁用只负责视觉反馈，同一轮事件的重复调用仍在这里拦截。
    func start<R: ModuleRoute>(_ route: R, router: ModuleRouter?, simulateFailure: Bool = false) {
        guard pending == nil else { return }
        guard
            let router,
            let task = router.task({ [weak self] in
                self?.state = .loading
                do {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    if simulateFailure { throw URLError(.timedOut) }
                    try Task.checkCancellation()
                    // 请求结束后继续等待宿主交付，审核拒绝也能回到失败状态。
                    // 成功跳转可能同步取消来源任务，不能在此处继续操作旧页面。
                    self?.state = .navigating
                    _ = try await router.openAndWait(route)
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

    /// UIKit 预展示也会让来源页消失，此时取消任务会撤销页面自己发起的 push。
    /// 等待交付时让路由器处理来源失效、转场失败和回执，网络阶段离开仍立即停止。
    func disappear() {
        if state != .navigating { cancel() }
    }

    /// 用户明确取消时无需等原任务结束。旧任务的收尾不能覆盖后续请求。
    func cancel() {
        pending?.cancel()
        finish(.idle)
    }

    private func finish(_ result: State) {
        pending = nil
        state = result
    }
}
