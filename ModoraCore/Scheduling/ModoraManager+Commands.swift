import Foundation

extension ModoraManager {
    // 切换代次，确保旧任务即使忽略取消并继续返回，也无法发布到新会话。
    package func reset(scope: ResetScope) {
        guard acceptsInput else {
            return
        }
        invalidateOutstanding(.reset(scope))
    }

    /// 撤销旧代次时，清理动作及捕获对象的析构都不能取得新会话的操作权限。
    func invalidateOutstanding(_ boundary: OperationCommand) {
        pendingNative = nil
        failedReceipt = nil
        let expired = contextGeneration
        contextGeneration = UUID()
        // 取消是协作式的，旧任务可能在 reset 返回后同步继续执行。先收回激活权限，
        // 即使清理命令仍在排队，旧任务也无法暂停新会话或更改返回策略。
        activation = UUID()
        cancelPageTasks()
        SceneOrigin.$current.withValue(SceneOrigin(self, generation: expired)) {
            awaitingDelivery?.reject(CancellationError())
            purgeInactiveStacks()
            discardRetainedPages()
            let previous = pageCompletion
            pageCompletion = nil
            previous?.cancel()
            pendingNavigation = nil
            let outgoing = outgoingRequests
            outgoingRequests.removeAll()
            // 同步工厂重入失效时，当前事务和等待展示的事务可能不同。
            pendingUI?.owner?.cancel()
            currentOperation?.cancel()
            for cancel in outgoing.values {
                cancel()
            }
            commandReview?.invalidate(nil)
            scheduler.discardPendingRequests()
            // 替换窗口的边界属于新代次，旧命令只保留状态迁移和退出清理。
            if case .lifecycle(let change, _) = boundary {
                scheduler.submit(.lifecycle(change, contextGeneration), to: self)
            } else {
                scheduler.submit(boundary, to: self)
            }
            eventState?.cancel(generation: expired)
        }
    }

    /// 等待当前命令队列清空。只能从容器外部等待，避免生命周期回调等待自己完成。
    public func waitUntilIdle() async {
        // prepare 或进入校验在等待当前命令完成时不能再等待自己的队列。
        // 跨窗口等待仍登记依赖边，发现闭环直接返回，避免两个窗口互相挂起。
        let endWait: (() -> Void)?
        do {
            endWait = try ServiceResolution.beginWait(for: self, type: ModoraManager.self)
        } catch {
            return
        }
        defer {
            endWait?()
        }
        // 对象析构可能刚刚记录释放请求，主线程唤醒任务还没运行。等待时也纳入这批工作。
        repeat {
            if !resourceScopes.isEmpty {
                releaseCoordinator.scheduleIfNeeded()
            }
            await scheduler.waitUntilIdle()
            // 只等正在执行的审核，不等待登录等需宿主交互的暂停条件。
            if acceptsInput, await commandReview?.waitForChecks() == true { continue }
            if resourceScopes.isEmpty || !releaseCoordinator.hasPending { break }
        } while true
    }

    package func enqueue(_ command: OperationCommand) {
        guard acceptsInput else {
            return
        }
        scheduler.submit(command, to: self)
    }

    /// 调度器只管理顺序，命令在这里转交各自的业务入口。常规回收统一在命令结束后评估。
    package func execute(_ command: OperationCommand) async {
        // 命令串行执行，提前返回和失败回滚同样要结算已发生的退出。
        // 服务和系统事件通常不改变页面，热路径只读取一个标记。
        defer {
            if needsNavigationUpdate {
                presentationOperations?.notifyNavigator(after: command)
                if !needsNavigationUpdate { awaitingDelivery?.finish() }
            }
        }
        switch command {
        case .resolveService(let run), .resolveRoute(let run), .performAction(let run): await run()
        case .releaseScopes: finishResolvedScopes(releaseCoordinator.drain())
        case .startSession: await moduleOperations?.resumeSession()
        case .start(let item):
            guard !isDisconnected else {
                return
            }
            await beginActivation(item, intent: .start)
        case .prewarm(let item):
            guard !isDisconnected else {
                return
            }
            await beginActivation(item, intent: .prewarm)
        case .lifecycle(let change, let generation):
            await apply(change, generation: generation)
            testSink?.record(lifecycleSnapshot)
        case .event(let delivery): await delivery.execute(in: self)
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
            if configuration.navigation.timing == .whenActive {
                executingNavigation = command
            }
            defer {
                executingNavigation = nil
            }
            await beginActivation(item, intent: .present(route: nil, navigation: .push))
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
            if configuration.navigation.timing == .whenActive {
                executingNavigation = command
            }
            defer {
                executingNavigation = nil
            }
            guard let routingOperations else {
                reportError(.routeNotFound(Swift.type(of: route)))
                return
            }
            await routingOperations.presentRoute(route)
        case .unload(let item, let policy): unloadModule(item, policy: policy)
        case .enable(let item): enableModule(item)
        case .sweep(let trigger):
            moduleOperations?.processReclamation(trigger)
            return
        case .dismiss(let token):
            guard let current = presentation,
                activation == token,
                current.generation == contextGeneration,
                let item = modulesByID[current.id]
            else { return }
            guard pendingNative == token else { return }
            // 正常根页关闭只显示安全占位。失败回退在所有旧资源交还之后单独调度。
            let failure = failedReceipt
            failedReceipt = nil
            let generation = contextGeneration, intent = navigationSequence
            presentationOperations?.exitModule(item)
            discardRetainedPages()
            history.removeAll()
            canGoBack = false
            let empty = fallbackStamp
            if let failure, failure.receipt == token, generation == contextGeneration,
                intent == navigationSequence, canNavigate,
                let route = SceneOrigin.$reviewing.withValue(
                    true,
                    operation: { fallbackProvider?(failure) }
                )
            {
                scheduler.recover(route, in: self, stamp: empty)
            }
            return
        case .back:
            if let (entry, route) = history.last {
                guard canNavigate else {
                    deferNavigation(command)
                    return
                }
                let chosen = scheduler.running?.destination(self) ?? (entry, route)
                executingNavigation = command
                defer {
                    executingNavigation = nil
                }
                await beginActivation(chosen.0, intent: .present(route: chosen.1, navigation: .pop))
            }
        case .pause(let value):
            guard value != isPaused else {
                return
            }
            isPaused = value
            if value {
                commandReview?.invalidate(nil)
                pendingNavigation = nil
            }
        case .destroy(let item): destroyIfUnused(item)
        case .reset(let scope): applyReset(scope)
        }
        moduleOperations?.reclaimUnusedModules(underMemoryPressure: false)
    }
}
