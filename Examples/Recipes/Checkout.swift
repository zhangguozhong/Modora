import Combine
import Foundation
import Modora

/// 每笔结算意图持有一个实例。修改商品或账号时更换实例。
/// 同一意图重试沿用后端认可的幂等键。需要跨进程恢复时，由业务层持久化这个键。
@MainActor
final class Checkout: ObservableObject {
    enum Phase: Equatable {
        case idle, unavailable, submitting, opening, submissionFailed, navigationFailed
        var busy: Bool { self == .submitting || self == .opening }
    }

    @Published
    private(set) var phase = Phase.idle
    private let key: UUID
    private var orderID: String?
    private var task: Task<Void, Never>?
    private var request: NavigationRequest?

    init(idempotencyKey: UUID) {
        key = idempotencyKey
    }

    /// 在按钮点击时调用。传入服务方法和项目已注册的支付路由构造器，避免任务强持有页面。
    /// 订单已创建而导航失败时只重试导航。支付页仍需由后端确认订单归属和最新状态。
    func start<R: ModuleRoute>(
        router: ModuleRouter,
        submit: @escaping @MainActor (UUID) async throws -> String,
        payment: @escaping @MainActor (String) -> R
    ) {
        guard task == nil else { return }
        let cached = orderID
        let key = key
        guard
            let work = router.task({ [weak self] in
                guard self != nil else { return }
                do {
                    let id: String
                    if let cached {
                        id = cached
                    } else {
                        id = try await submit(key)
                        // 即使网络库不响应取消，迟到的响应也不能覆盖下一次请求。
                        try Task.checkCancellation()
                        self?.orderID = id
                    }
                    guard self != nil else { return }
                    self?.phase = .opening
                    let route = payment(id)
                    try Task.checkCancellation()
                    let handle = router.submit(route)
                    self?.request = handle
                    do {
                        _ = try await handle.value()
                    } catch {
                        // 等待失败不一定意味着底层导航已经结束。只撤销本次局部句柄，
                        // 防止迟到的错误误取消用户重试后发出的新请求。
                        if !handle.isFinished { handle.cancel() }
                        throw error
                    }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.finish(self.orderID == nil ? .submissionFailed : .navigationFailed)
                }
            })
        else {
            // 旧页面、窗口正在切换等情况可能拿不到任务。没有发单，不能提示下单失败。
            phase = .unavailable
            return
        }
        task = work
        phase = cached == nil ? .submitting : .opening

        // 页面可能在闭包第一次执行前离开，所以不能只在受管任务内部清理。
        Task { [weak self] in
            await work.value
            guard let self, self.task == work else { return }
            self.finish(.idle)
        }
    }

    /// 由取消按钮调用。取消等待不能撤销已被服务器接受的订单。
    func cancel() {
        task?.cancel()
        request?.cancel()
        finish(.idle)
    }

    /// 用于 viewWillDisappear 或 onDisappear。自己的 push 也会触发消失，
    /// 在预展示阶段无条件取消会导致本次导航回滚。
    func disappeared() {
        if phase == .submitting { cancel() }
    }

    private func finish(_ result: Phase) {
        task = nil
        request = nil
        phase = result
    }
}
