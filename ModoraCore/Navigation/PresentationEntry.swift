import Foundation
/// 保留页只拥有本次访问的展示、页面资源和交互。接收方按访问令牌关联，禁止由闭包内容推断。
@MainActor
package struct PresentationEntry {
    package let view: ModulePresentation
    package let scope: ResourceScope?
    package let receiver: UUID?
    package let reply: PageCompletion?
    package init(
        view: ModulePresentation,
        scope: ResourceScope?,
        reply: PageCompletion?,
        receiver: UUID?
    ) {
        self.receiver = receiver
        self.view = view
        self.scope = scope
        self.reply = reply
    }
    func uses(_ ids: Set<ObjectIdentifier>) -> Bool {
        ids.contains(view.id) || scope?.providers.isDisjoint(with: ids) == false
    }
}
/// 普通子任务继承值类型凭据，不会延长窗口、页面或服务的生命期。
package enum PageActivation {
    @TaskLocal
    package static var epoch: UUID?
}
extension ModoraManager {

    func cancelPageTasks() {
        guard !pageTasks.isEmpty else { return }
        let old = pageTasks
        cancelledPageTaskCount &+= old.count
        pageTasks.removeAll()
        for task in old.values { task.cancel() }
    }
    func allowsTask(_ id: UUID) -> Bool {
        acceptsInput && pendingNative == nil && presentation?.token == id
    }
    /// 先从历史中摘除所有权，再执行可能重入的用户清理回调。
    package func discardRetainedPages() {
        guard retainDepth > 0 else { return }
        let old = retainedEntries
        for index in history.entries.indices { history.entries[index].live = nil }
        for entry in old.reversed() {
            entry.reply?.cancel()
            entry.scope?.release()
        }
    }
    /// 返回仍经过原审核和事务。所有可失败检查必须早于移除历史及关闭旧交互。
    package func restoreRetainedPage(
        _ id: UUID,
        _ request: ScheduledRequest,
        _ transaction: OperationTransaction
    ) throws {
        (navigator as? HostCheckpoint)?.checkHost()
        guard request.returnOrigin == activation,
            let index = history.entries.firstIndex(where: { $0.live?.view.token == id }),
            let entry = history.entries[index].live, entry.view.generation == contextGeneration,
            entry.view.id == activeModuleID, !entry.uses(disabledModuleIDs)
        else { throw RequestFailure.replaced }
        try validateDeparture()
        try transaction.checkBudget()
        try transaction.validate(in: self)
        try finishPresentation(transaction)
        transaction.commit(in: self)
        let removed = history.entries.suffix(from: index + 1).compactMap(\.live)
        history.entries.removeSubrange(index...)
        let old = dependencies.detach(), reply = pageCompletion
        pageCompletion = nil
        dependencies.replacePageScope(entry.scope)
        receiver = entry.receiver
        presentation = entry.view
        if contextGeneration == entry.view.generation {
            pageCompletion = entry.reply?.isOpen == true ? entry.reply : nil
        } else {
            entry.reply?.cancel()
        }
        canGoBack = !history.isEmpty
        reply?.cancel()
        old?.release()
        for page in removed.reversed() {
            page.reply?.cancel()
            page.scope?.release()
        }
    }
    /// 从根向栈顶传递明确的接收方失效关系，独立业务回调不会因前一页面退出而误删。
    func removeAffectedPages(_ victims: Set<ObjectIdentifier>) {
        guard retainDepth > 0 else { return }
        let catalog = self.catalog
        var lost = Set<UUID>(), removed = [PresentationEntry]()
        history.entries.removeAll { row in
            guard let entry = row.live else { return false }
            // 同一子应用可挂载多个路由组。只按宿主判断会遗漏被单独卸载的路由组。
            let source = entry.view.route.flatMap {
                catalog.routes.source(for: ObjectIdentifier(Swift.type(of: $0)))
            }
            let invalid =
                source.map(victims.contains) == true || entry.uses(victims)
                || entry.receiver.map(lost.contains) == true
            if invalid {
                lost.insert(entry.view.token)
                removed.append(entry)
            }
            return invalid
        }
        if !removed.isEmpty {
            // 栈顶可能没有变化，仍需通知适配器移除已失效的返回目标。
            objectWillChange.send()
            needsNavigationUpdate = navigator != nil
        }
        if receiver.map(lost.contains) == true, let id = activeModuleID, let item = modulesByID[id]
        {
            presentationOperations?.exitModule(item)
        }
        for entry in removed.reversed() {
            entry.reply?.cancel()
            entry.scope?.release()
        }
    }
}

extension ModoraManager {
    // 仅在空闲时接纳保序删除。快照包括完整历史和当前访问，不能只比对栈顶。
    package func prune(_ base: [UUID], to next: [UUID]) -> Bool {
        guard currentOperation == nil, scheduler.running == nil, pendingNative == nil,
            !navigationHostClosed, let current = presentation,
            current.generation == contextGeneration,
            exitGuard == nil, current.navigationPolicy == .standard,
            history.entries.map({ $0.token }) + [current.token] == base,
            next.last == current.token, next.count < base.count
        else { return false }
        let keep = Set(next)
        guard base.filter(keep.contains) == next else { return false }
        let lost = Set(base).subtracting(keep)
        guard receiver.map(lost.contains) != true,
            history.entries.allSatisfy({ row in
                row.live != nil && row.policy == .standard
                    && row.live?.receiver.map(lost.contains) != true
            })
        else { return false }
        let victims = history.entries.filter { lost.contains($0.token) }.compactMap { $0.live }
        history.entries.removeAll { lost.contains($0.token) }
        navigationSequence &+= 1
        canGoBack = !history.isEmpty
        objectWillChange.send()
        for entry in victims.reversed() {
            entry.reply?.cancel()
            entry.scope?.release()
        }
        return true
    }
    package var permitsHostAction: Bool { (navigator as? HostCheckpoint)?.ownsPage ?? true }
}
