import Foundation

/// 页面范围内的路由入口。容器会丢弃已失效页面发出的请求。
@MainActor
public struct ModuleRouter {
    // 页面、导航快照和注入属性共享同一个不可变入口。复制路由器时只传递一个引用，
    // 避免重复复制两个 UUID 和创建弱引用存储，窗口本身仍由宿主持有。
    private final class Endpoint {
        weak var manager: ModoraManager?
        let token: UUID
        let generation: UUID

        init(manager: ModoraManager, token: UUID, generation: UUID) {
            self.manager = manager
            self.token = token
            self.generation = generation
        }
    }

    private let endpoint: Endpoint
    // 候选页一次性登记，事务失败即丢弃，不在恢复旧页面时重放。
    @discardableResult
    public func onActivate(_ body: @escaping @MainActor () async -> Void) -> Bool {
        guard let ownerManager = manager, ownerManager.contextGeneration == generation,
            ownerManager.acceptsInput
        else {
            return false
        }
        if let transaction = ownerManager.currentOperation, transaction.renderingToken == token,
            !transaction.isCancelled
        {
            transaction.firstJobs.append(body)
            return true
        }
        return task(body) != nil
    }
    /// 在用户发起操作时绑定本次页面激活周期。不要等网络回调到达才创建任务，否则可能绑定到新一轮展示。
    /// 框架观察到覆盖、离开、重置或断开后会取消受管任务。即使恢复同一页面，旧任务也不能提交新路由。
    /// 取消需要业务协作。在等待结束后、修改界面前检查 Task.isCancelled。已完成的服务端写入不会回滚。
    /// 普通子任务可继承来源，但不自动继承取消。独立回调与 Task.detached 无法可靠恢复来源。
    /// 只绑定页面交互。需要跨页完成的订单同步交给服务。连续点击的去重由业务决定。
    /// 如果任务等待的跳转已提交，旧页取消不会撤销新页的展示回执或回调。
    /// 取得回执表示导航交付成功，并不恢复旧页权限。需要主动退订时请保留并取消请求句柄。
    /// 返回 nil 表示当前无法启动任务，闭包不会执行。
    @discardableResult
    public func task(_ body: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
        guard let host = manager, host.acceptsInput, host.permitsHostAction,
            host.pendingNative == nil,
            host.presentation?.token == token, host.contextGeneration == generation
        else { return nil }
        let id = UUID()
        // 在创建任务时固定凭据。晚于恢复才开始运行的任务也不能补领新权限。
        let work = PageActivation.$epoch.withValue(host.pageTaskEpoch) {
            Task { @MainActor [weak host] in
                defer { host?.pageTasks[id] = nil }
                guard host?.permitsHostAction == true, manager?.allowsTask(token) == true,
                    !Task.isCancelled
                else { return }
                await body()
            }
        }
        host.pageTasks[id] = work
        return work
    }

    package init(manager: ModoraManager, token: UUID, generation: UUID) {
        endpoint = Endpoint(manager: manager, token: token, generation: generation)
    }

    package var manager: ModoraManager? {
        guard let ownerManager = endpoint.manager,
            PageActivation.epoch == nil
                || (PageActivation.epoch == ownerManager.pageTaskEpoch && !Task.isCancelled)
        else { return nil }
        return ownerManager
    }
    package var token: UUID {
        endpoint.token
    }
    package var generation: UUID {
        endpoint.generation
    }
}
