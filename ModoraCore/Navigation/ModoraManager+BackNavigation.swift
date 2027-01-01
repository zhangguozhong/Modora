import Foundation

extension ModoraManager {
    package var fallbackStamp: FallbackStamp {
        FallbackStamp(
            generation: contextGeneration,
            activation: activation,
            sequence: navigationSequence
        )
    }

    package func navigationPolicy(
        for item: ModuleDescriptor,
        route: (any ModuleRoute)?,
        target: UUID?
    ) -> NavigationPolicy {
        let declared = (route as? any NavigationPolicyProviding)?.navigationPolicy
        let host = navigationPolicyForModule?(item)
        let previous = target.flatMap { id in history.entries.first { $0.token == id }?.policy }
        return (declared ?? host ?? NavigationPolicy()).combining(host).combining(previous)
    }

    /// 同步纯判断，可能在异步审核前和提交前多次执行。保存确认由宿主完成后重新请求返回。
    /// 安装期间统一使用受控返回。捕获宿主时应使用弱引用。
    public func setBackHandler(_ handler: ((BackContext) -> Bool)?) {
        guard acceptsInput else { return }
        exitGuard = handler
    }

    /// 异步进入审核必须发生在物理改栈之前。原生手势不能等待时由宿主发起受控返回。
    package func needsEntryReview(_ target: ModuleDescriptor) -> Bool {
        target.id != activeModuleID && moduleOperations?.requiresEntryCheck(target) == true
    }
    public var allowsNativeBack: Bool {
        if history.entries.contains(where: { needsEntryReview($0.request.0) }) { return false }
        guard let top = presentation, !history.isEmpty,
            top.navigationPolicy.backBehavior == .automatic, exitGuard == nil
        else { return false }
        return !history.entries.dropFirst().contains { $0.policy.backBehavior == .reviewFirst }
    }

    /// 仅用于确认能够提前保护内容的原生适配器。找不到精确目标时禁止改退其他同类型页面。
    public func allowsNativeBack(to target: UUID, protectingContent: Bool) -> Bool {
        guard pendingNative == nil, let row = history.entries.first(where: { $0.token == target }),
            protectingContent || row.policy.contentProtection == .standard
        else { return false }
        return permits(target, native: true)
    }

    /// 离开集合从栈顶到目标的后一项。回调期间不允许发起新的业务导航或重置当前事务。
    func permits(_ id: UUID, native: Bool) -> Bool {
        guard let index = history.entries.firstIndex(where: { $0.token == id }) else {
            return false
        }
        let removed = history.entries.dropFirst(index + 1)
        if native {
            if needsEntryReview(history.entries[index].request.0) { return false }
            return exitGuard == nil && presentation?.navigationPolicy.backBehavior != .reviewFirst
                && !removed.contains { $0.policy.backBehavior == .reviewFirst }
        }
        guard let check = exitGuard else { return true }
        return SceneOrigin.$reviewing.withValue(true) {
            if let current = presentation,
                !check(
                    BackContext(
                        sourceID: current.token,
                        destinationID: id,
                        sourcePage: current.page,
                        route: current.route
                    )
                )
            {
                return false
            }
            return removed.reversed().allSatisfy { row in
                check(
                    BackContext(
                        sourceID: row.token,
                        destinationID: id,
                        sourcePage: row.live?.view.page,
                        route: row.request.1
                    )
                )
            }
        }
    }

    /// 目标构造或登录审核期间可能发生新的物理离栈。旧命令不得在事务提交点覆盖用户意图。
    package func validateDeparture() throws {
        guard let request = scheduler.running else { return }
        if request.isNavigation && request.submittedAfterPop != lastConfirmedPop {
            throw RequestFailure.replaced
        }
        if let id = request.destinationID {
            guard request.returnOrigin == activation,
                permits(id, native: request.nativeReceipt != nil)
            else { throw RequestFailure.unavailable }
        }
    }

    /// 只接受当前激活周期的一次成功离栈。先锁定窗口再取消任务，取消处理器可能同步重置会话。
    package func confirmPhysicalPop(_ ticket: UUID, target: UUID?) {
        guard acceptsInput, presentation?.generation == contextGeneration, activation == ticket,
            pendingNative == nil
        else {
            return
        }
        let generation = contextGeneration
        pendingNative = ticket
        lastConfirmedPop = ticket
        objectWillChange.send()
        commandReview?.invalidate([])
        cancelPageTasks()
        guard generation == contextGeneration, pendingNative == ticket, activation == ticket else {
            return
        }
        PageActivation.$epoch.withValue(nil) {
            if let target {
                scheduler.retainedBack(self, target, native: ticket)
            } else {
                enqueue(.dismiss(ticket))
            }
        }
    }
}

extension ModoraManager {
    /// 原生返回菜单能越过受管根页到达宿主前缀，因此这里也必须检查根页。
    package var requiresControlledBoundary: Bool {
        exitGuard != nil || presentation?.navigationPolicy.backBehavior == .reviewFirst
            || history.entries.contains {
                $0.policy.backBehavior == .reviewFirst || needsEntryReview($0.request.0)
            }
    }
    /// 整段退出是已经发生的物理事实，不能解释成普通的上一页请求。
    /// 先作废待审回执与恢复请求，再串行复用 dismiss 清理页面和保留历史。
    /// 不改变窗口代次，场景服务、独立解析的组件和其他窗口仍由原所有者管理。
    package func retireNavigationSegment(permanent: Bool) {
        guard !navigationHostClosed else { return }
        navigationHostClosed = permanent
        let ticket = UUID()
        lastConfirmedPop = ticket
        navigationSequence &+= 1
        failedReceipt = nil
        let old = fallbackRequest
        fallbackRequest = nil
        let active = presentation?.generation == contextGeneration
        if active {
            retiredTicket = permanent ? nil : ticket
            pendingNative = ticket
            activation = ticket
            scheduler.submit(.dismiss(ticket), to: self)
        }
        // 拒绝等待者可能触发重入，必须在关闭凭据生效后再通知。
        awaitingDelivery?.reject(CancellationError())
        pendingNavigation = nil
        old?.cancel()
        commandReview?.invalidate([])
        if active && activation == ticket { cancelPageTasks() }
    }
}
