import Foundation

/// 每个窗口单独维护待执行命令。队列只负责存取、取消和计数；启动消费者、
/// 跳数限制、导航审核与事务执行仍由 CommandScheduler 负责。
/// 使用引用类型让取消回调弱引用队列，不捕获管理器，也不跨业务回调持有 inout。
@MainActor
final class PendingCommandQueue {
    /// 入队时保留来源而不延迟入队，确保用户点击和事务命令仍按真实时间排序。
    final class PendingCommand {

        var payload: OperationCommand?
        let origin: OperationOrigin?
        let request: ScheduledRequest?
        init(command: OperationCommand, origin: OperationOrigin?, request: ScheduledRequest?) {
            self.payload = command
            self.origin = origin
            self.request = request
        }
    }

    /// waiting 只计占用容量的请求，count 还包括清理命令和前台恢复槽。
    /// 取消后立即释放负载，空槽留到出队或批量压缩时移除。
    private(set) var waiting = 0
    private var discarded = 0
    private var commandQueue = FIFOQueue<PendingCommand>()
    /// 激活时恢复的请求优先于后续点击，但仍须经过跳数限制和来源校验。
    private var resumed: PendingCommand?
    func resumeNavigation(
        _ command: OperationCommand,
        source: OperationOrigin?,
        request: ScheduledRequest?
    ) {
        resumed = PendingCommand(command: command, origin: source, request: request)
    }
    var count: Int {
        commandQueue.count - discarded + (resumed == nil ? 0 : 1)
    }

    var last: PendingCommand? { commandQueue.last }

    func append(_ command: OperationCommand, origin: OperationOrigin?, request: ScheduledRequest?) {
        let slot = PendingCommand(command: command, origin: origin, request: request)
        commandQueue.append(slot)
        if let request {
            waiting += 1
            request.detach = { [weak slot, weak self] in
                guard let slot, let self else { return }
                self.waiting -= 1
                self.discarded += 1
                slot.payload = nil
                // 连续取消时按比例压缩空槽，避免队首挂起期间无限积累空壳。
                if self.discarded >= self.commandQueue.count - self.discarded {
                    self.commandQueue.removeAll { $0.payload == nil }
                    self.discarded = 0
                }
            }
        }
    }

    /// 正常出队与宿主等待期间的提前出队必须同时摘除取消回调。
    /// 否则正在执行的请求被取消时会再次扣减容量。
    private func startConsuming(_ slot: PendingCommand) {
        guard let request = slot.request else { return }
        waiting -= 1
        request.detach = nil
    }

    /// 遇到重置等边界后，即使后面有独立服务也不能越过。每次提取后
    /// 重新检查边界，因为执行独立工作可能同步触发队列变更。
    func popIndependent() -> PendingCommand? {
        var stop = false
        guard
            let item = commandQueue.popReady({ slot in
                guard !stop, let command = slot.payload else { return false }
                switch command {
                case .releaseScopes: return true
                case .resolveService:
                    return slot.request?.independent != nil && slot.request?.sourceActivation == nil
                case .route, .open, .back: return false
                default:
                    stop = true
                    return false
                }
            })
        else { return nil }
        startConsuming(item)
        return item
    }

    func nextCommand() -> PendingCommand? {
        if let resumed {
            self.resumed = nil
            if resumed.origin?.revoked == true {
                resumed.request?.reject(CancellationError())
            } else {
                return resumed
            }
        }
        while let next = commandQueue.popFirst() {
            guard next.payload != nil else {
                discarded -= 1
                continue
            }
            startConsuming(next)
            if next.origin?.revoked != true {
                return next
            }
            // 失败回调派生的事件不应唤醒新的业务模块，但系统完成回调必须恰好结算一次。
            next.request?.reject(CancellationError())
            if case .event(let delivery) = next.payload {
                delivery.finish(.cancelled)
            }
        }
        return nil
    }

    /// 重置时丢弃会重新创建旧业务的请求，保留必须处理的退出、事件结算和资源清理。
    func discardPendingRequests() {
        let prior = resumed
        resumed = nil
        var removed: [ScheduledRequest] = []
        commandQueue.removeAll {
            if let request = $0.request {
                request.detach = nil
                removed.append(request)
                return true
            }
            switch $0.payload {
            case .open, .route, .back, .start, .prewarm, .startSession: return true
            default: return false
            }
        }
        waiting = 0
        discarded = 0
        prior?.request?.reject(CancellationError())
        for request in removed { request.reject(ModoraError.injectionEnded) }
    }
}
