import Foundation

/// 一个管理器拥有一个主执行器调度器。队列本身不理解窗口和服务状态。
/// 等待业务准备期间继续接收入队操作，但不会同时启动第二个消费者。
@MainActor
package final class CommandScheduler {
    /// 入队时保留来源而不延迟入队，确保用户点击和事务命令仍按真实时间排序。
    private struct Scheduled {
        let command: OperationCommand
        let origin: OperationOrigin?
    }
    private var commandQueue = FIFOQueue<Scheduled>()
    /// 激活时恢复的请求优先于后续点击，但仍须经过跳数限制和来源校验。
    private var resumed: Scheduled?
    func resumeNavigation(_ command: OperationCommand, source: OperationOrigin?) {
        resumed = Scheduled(command: command, origin: source)
    }
    var count: Int {
        commandQueue.count + (resumed == nil ? 0 : 1)
    }
    private func nextCommand() -> Scheduled? {
        if let resumed {
            self.resumed = nil
            if resumed.origin?.revoked != true {
                return resumed
            }
        }
        while let next = commandQueue.popFirst() {
            if next.origin?.revoked != true {
                return next
            }
            // 失败回调派生的事件不应唤醒新的业务模块，但系统完成回调必须恰好结算一次。
            if case .event(let delivery) = next.command {
                delivery.finish(.cancelled)
            }
        }
        return nil
    }

    private var commandProcessingTask: Task<Void, Never>?

    /// 重置时丢弃会重新创建旧业务的请求，保留必须处理的退出、事件结算和资源清理。
    func discardPendingRequests() {
        resumed = nil
        commandQueue.removeAll {
            switch $0.command {
            case .open, .route, .back, .start, .prewarm, .startSession: return true
            default: return false
            }
        }
    }

    package func waitUntilIdle() async {
        while let commandProcessingTask {
            await commandProcessingTask.value
        }
    }

    // 合并相邻的同入口请求。由唯一工作任务消费队列，避免回调引发嵌套状态切换。
    package func submit(_ command: OperationCommand, to manager: ModoraManager) {
        let origin: OperationOrigin?
        switch command {
        case .open, .route, .start, .prewarm, .back, .startSession, .event,
            .pause, .unload, .enable, .destroy, .sweep(.memoryPressure):
            origin = OperationOrigin.current
        case .lifecycle, .reset, .sweep(.routine), .releaseScopes, .resolveService, .resolveRoute,
            .performAction:
            // 窗口边界、清理及携带 continuation 的请求必须独立结算。
            origin = nil
        }
        if case .open(let item) = command,
            commandQueue.last?.origin === origin,
            case .open(let last) = commandQueue.last?.command, item.id == last.id
        {
            return
        }
        // 仅折叠相邻的普通回收。内存压力通知与用户命令必须保持原有次序。
        if case .sweep(.routine) = command, case .sweep(.routine) = commandQueue.last?.command {
            return
        }
        commandQueue.append(Scheduled(command: command, origin: origin))
        guard commandProcessingTask == nil else {
            return
        }
        commandProcessingTask = Task { [weak self, weak manager] in
            guard let self, let manager else {
                return
            }
            // 消费者不继承某一个事件处理者的写入许可。
            if OperationOrigin.current != nil || ServiceResolution.current != nil {
                await OperationOrigin.$current.withValue(nil) {
                    await ServiceResolution.$current.withValue(nil) {
                        await EventExecution.$current.withValue(nil) {
                            await self.drain(for: manager)
                        }
                    }
                }
                return
            }
            if EventExecution.current == nil {
                await self.drain(for: manager)
                return
            }
            await EventExecution.$current.withValue(nil) {
                await self.drain(for: manager)
            }
        }
    }

    /// 无窗口宿主同样需要会话身份，防止旧登录的任务跨过重置边界。
    private func drain(for manager: ModoraManager) async {
        let epoch = manager.contextGeneration
        await SceneOrigin.$current.withValue(SceneOrigin(manager, generation: epoch)) {
            await drainBatch(for: manager, generation: epoch)
        }
    }

    // 限制一次连续导航的跳数，防止页面互相重定向导致队列永不结束。
    private func drainBatch(for manager: ModoraManager, generation: UUID) async {
        defer {
            commandProcessingTask = nil
        }
        var hops = 0
        while let scheduled = nextCommand() {
            let command = scheduled.command
            manager.commandSource = scheduled.origin
            defer {
                manager.commandSource = nil
            }
            switch command {
            case .route, .open, .back:
                // 尚未取得展示许可的请求不会执行页面构建，也不能消耗重定向预算。
                if manager.configuration.navigationTiming == .whenActive && !manager.canNavigate {
                    break
                }
                hops += 1
                guard hops <= manager.configuration.maximumNavigationHops else {
                    manager.reportError(
                        .navigationLimitExceeded(manager.configuration.maximumNavigationHops)
                    )
                    continue
                }
            default: break
            }
            let origin = manager.commandGeneration(command)
            if origin == generation {
                await manager.execute(command)
            } else {
                await SceneOrigin.$current.withValue(SceneOrigin(manager, generation: origin)) {
                    await manager.execute(command)
                }
            }
        }
    }
}
