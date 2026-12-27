import Foundation

extension ModoraManager {
    // 切换代次，确保旧任务即使忽略取消并继续返回，也无法发布到新会话。
    func reset(scope: ResetScope) {
        guard acceptsInput else {
            return
        }
        invalidateOutstanding(.reset(scope))
    }

    /// 先提交边界命令再发出取消回调，取消回调仍受原代次约束。
    func invalidateOutstanding(_ boundary: OperationCommand) {
        let expired = contextGeneration
        contextGeneration = UUID()
        pendingNavigation = nil
        currentOperation?.cancel()
        scheduler.discardPendingRequests()
        // 替换窗口的边界属于新代次，旧命令只保留状态迁移和退出清理。
        if case .lifecycle(let change, _) = boundary {
            scheduler.submit(.lifecycle(change, contextGeneration), to: self)
        } else {
            scheduler.submit(boundary, to: self)
        }
        SceneOrigin.$current.withValue(SceneOrigin(self, generation: expired)) {
            events.cancel(generation: expired)
        }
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

    func enqueue(_ command: OperationCommand) {
        guard acceptsInput else {
            return
        }
        scheduler.submit(command, to: self)
    }

    /// 调度器只管理顺序，命令在这里转交各自的业务入口。常规回收统一在命令结束后评估。
    func execute(_ command: OperationCommand) async {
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
            guard canNavigate else {
                if !disabledModuleIDs.contains(item.id) {
                    deferNavigation(command)
                }
                return
            }
            if configuration.navigationTiming == .whenActive {
                executingNavigation = command
            }
            defer {
                executingNavigation = nil
            }
            await activate(item, intent: .present(route: nil, navigation: .push))
        case .route(let route, let source):
            if let source, !acceptsRouter(source.token, generation: source.generation) {
                return
            }
            guard canNavigate else {
                if catalog.routes.canOpen(ObjectIdentifier(Swift.type(of: route))) {
                    deferNavigation(command)
                }
                return
            }
            if configuration.navigationTiming == .whenActive {
                executingNavigation = command
            }
            defer {
                executingNavigation = nil
            }
            await presentRoute(route)
        case .unload(let item, let policy): unloadModule(item, policy: policy)
        case .enable(let item): enableModule(item)
        case .sweep(let trigger):
            processReclamation(trigger)
            return
        case .back:
            if let (entry, route) = history.last {
                guard canNavigate else {
                    deferNavigation(command)
                    return
                }
                executingNavigation = command
                defer {
                    executingNavigation = nil
                }
                await activate(entry, intent: .present(route: route, navigation: .pop))
            }
        case .pause(let value):
            guard value != isPaused else {
                return
            }
            isPaused = value
            if value {
                pendingNavigation = nil
            }
        case .destroy(let item): destroyIfUnused(item)
        case .reset(let scope): applyReset(scope)
        }
        reclaimUnusedModules(underMemoryPressure: false)
    }
}
