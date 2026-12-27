import Foundation

extension ModoraManager {
    // 切换代次，确保旧任务即使忽略取消并继续返回，也无法发布到新会话。
    func reset(scope: ResetScope) {
        guard EventExecution.current?.valid != false else {
            return
        }
        invalidateOutstanding(.reset(scope))
    }

    /// 先提交边界命令再发出取消回调，允许回调重入时按新代次排队。
    func invalidateOutstanding(_ boundary: ModuleCommand) {
        let expired = contextGeneration
        contextGeneration = UUID()
        currentActivation?.cancel()
        scheduler.discardPendingRequests()
        // 替换窗口的边界属于新代次，旧命令只保留状态迁移和退出清理。
        if case .lifecycle(let change, _) = boundary {
            receive(change)
        } else {
            enqueue(boundary)
        }
        events.cancel(generation: expired)
    }

    /// 等待当前命令队列清空。只能从容器外部等待，避免生命周期回调等待自己完成。
    public func waitUntilIdle() async {
        // 对象析构可能刚刚记录释放请求，主线程唤醒任务还没运行。等待时也纳入这批工作。
        repeat {
            if !routeScopes.isEmpty {
                releaseCoordinator.scheduleIfNeeded()
            }
            await scheduler.waitUntilIdle()
        } while !routeScopes.isEmpty && releaseCoordinator.hasPending
    }

    func enqueue(_ command: ModuleCommand) {
        guard EventExecution.current?.valid != false else {
            return
        }
        scheduler.submit(command, to: self)
    }

    /// 调度器只管理顺序，命令在这里转交各自的业务入口。常规回收统一在命令结束后评估。
    func execute(_ command: ModuleCommand) async {
        // 命令串行执行，提前返回和失败回滚同样要结算已发生的退出。
        // 服务和系统事件通常不改变页面，热路径只读取一个标记。
        defer {
            if needsNavigationUpdate {
                notifyNavigator(after: command)
            }
        }
        switch command {
        case .resolveService(let run), .resolveRoute(let run), .performAction(let run): await run()
        case .releaseScopes: finishResolvedScopes(releaseCoordinator.drain())
        case .startSession: await resumeSession()
        case .start(let item):
            guard !isDisconnected else {
                return
            }
            await activate(item, intent: .start)
        case .prewarm(let item):
            guard !isDisconnected else {
                return
            }
            await activate(item, intent: .prewarm)
        case .lifecycle(let change, let generation): await apply(change, generation: generation)
        case .event(let delivery): await deliver(delivery)
        case .open(let item):
            guard item.isSubApp else {
                reportError(.notNavigable(item.type))
                return
            }
            if canNavigate {
                await activate(item, intent: .present(route: nil, navigation: .push))
            }
        case .route(let route): await presentRoute(route)
        case .unload(let item, let policy): unloadModule(item, policy: policy)
        case .enable(let item): enableModule(item)
        case .sweep(let trigger):
            processReclamation(trigger)
            return
        case .back:
            if canNavigate, let (entry, route) = history.last {
                await activate(entry, intent: .present(route: route, navigation: .pop))
            }
        case .pause(let value):
            guard value != isPaused else {
                return
            }
            isPaused = value
        case .destroy(let item): destroyIfUnused(item)
        case .reset(let scope): applyReset(scope)
        }
        reclaimUnusedModules(underMemoryPressure: false)
    }
}
