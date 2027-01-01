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
    /// 将异步操作绑定到本次展示。请在发起操作时调用，跨越覆盖、重置或断开后旧任务不能提交路由操作。
    /// 不自动撤销已经发生的网络或数据库写入。任务被取消后业务仍需协作检查取消。
    /// 返回 nil 表示页面已经失去执行权限。
    @discardableResult
    public func task(_ body: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
        guard let host = manager, host.acceptsInput, host.permitsHostAction,
            host.pendingNative == nil,
            host.presentation?.token == token, host.contextGeneration == generation
        else { return nil }
        let id = UUID()
        // 在创建任务时固定凭据。晚于恢复才开始运行的任务也不能补领新权限。
        let work = PageActivation.$epoch.withValue(host.activation) {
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
            PageActivation.epoch == nil || PageActivation.epoch == ownerManager.activation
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
