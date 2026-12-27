/// 一个管理器拥有一个主执行器调度器。队列本身不理解窗口和服务状态。
/// 等待业务准备期间继续接收入队操作，但不会同时启动第二个消费者。
@MainActor
final class ModuleCommandScheduler {
    private var commandQueue = FIFOQueue<ModuleCommand>()
    private var commandProcessingTask: Task<Void, Never>?

    /// 重置时丢弃会重新创建旧业务的请求，保留必须处理的退出、事件结算和资源清理。
    func discardPendingRequests() {
        commandQueue.removeAll {
            switch $0 {
            case .open, .route, .back, .start, .prewarm, .startSession: return true
            default: return false
            }
        }
    }

    func waitUntilIdle() async {
        while let commandProcessingTask {
            await commandProcessingTask.value
        }
    }

    // 合并相邻的同入口请求。由唯一工作任务消费队列，避免回调引发嵌套状态切换。
    func submit(_ command: ModuleCommand, to manager: ModoraManager) {
        if case .open(let item) = command,
            case .open(let last) = commandQueue.last, item.id == last.id
        {
            return
        }
        // 仅折叠相邻的普通回收。内存压力通知与用户命令必须保持原有次序。
        if case .sweep(.routine) = command, case .sweep(.routine) = commandQueue.last {
            return
        }
        commandQueue.append(command)
        guard commandProcessingTask == nil else {
            return
        }
        commandProcessingTask = Task { [weak self, weak manager] in
            guard let self, let manager else {
                return
            }
            // 消费者不继承某一个事件处理者的写入许可。
            if EventExecution.current == nil {
                await self.drain(for: manager)
                return
            }
            await EventExecution.$current.withValue(nil) {
                await self.drain(for: manager)
            }
        }
    }

    // 限制一次连续导航的跳数，防止页面互相重定向导致队列永不结束。
    private func drain(for manager: ModoraManager) async {
        defer {
            commandProcessingTask = nil
        }
        var hops = 0
        while let command = commandQueue.popFirst() {
            switch command {
            case .route, .open, .back:
                hops += 1
                guard hops <= manager.configuration.maximumNavigationHops else {
                    manager.reportError(
                        .navigationLimitExceeded(manager.configuration.maximumNavigationHops)
                    )
                    continue
                }
            default: break
            }
            await manager.execute(command)
        }
    }
}
