import Foundation
import ModoraCore

/// 本次投影的身份，不能持有页面、业务闭包或导航栈。
public struct NavigationProjection: Equatable {
    public let binding: UUID
    public let snapshot: NavigationPathSnapshot
    public let controlled: Bool
    /// 来源于实际保留的访问。策略收紧只改变返回权限，不重排路径，
    /// 否则 SwiftUI 会把同一个访问当作新页面再次挂载。
    public let ids: [UUID]
}
/// 每个受管栈段由一个窗口内的管理器独占。只比较值快照，所有历史和页面资源仍归管理器。
/// 作为 navigator 注入后由管理器持有，反向引用与适配器回调均应使用弱引用。
@MainActor
public final class NavigationSession: NavigationPolicyObserving {
    /// 仅限制单次宿主确认等待，不能用来判断页面是否已经退出。
    package let transitionLimit: TimeInterval
    public init(transitionLimit: TimeInterval = 3) {
        precondition(
            transitionLimit > 0 && transitionLimit.isFinite
                && transitionLimit < Double(Int64.max) / 1e9
        )
        self.transitionLimit = transitionLimit
    }
    /// 每次授予任务、回调或结果权限前重新核对物理宿主。
    package var hostProof: (() -> Bool)?
    private var selected: Bool { manager?.navigator === self }
    /// 宿主只在原生页覆盖已知访问时提供证明。闭包必须核对完整栈和顶页身份，
    /// 不能让旧页任务借用新页面的权限，也不能在切换窗口或重新绑定后继续使用。
    package var captureNative: (() -> (@MainActor () -> Bool)?)?
    package func nativeOrigin() -> (@MainActor () -> Bool)? {
        guard PageActivation.epoch == nil, selected, deliver != nil, !staging, let manager,
            manager.navigationIsActive,
            !manager.visibleIsProtected, manager.permitsBackMenu,
            let origin = captureNative?()
        else { return nil }
        let stamp = binding, generation = manager.contextGeneration
        return { [weak self, weak manager] in
            guard let self, let manager else { return false }
            return self.selected && self.binding == stamp && manager.contextGeneration == generation
                && manager.navigationIsActive && !manager.visibleIsProtected
                && manager.permitsBackMenu && origin()
        }
    }
    package var ownsPage: Bool {
        guard selected, deliver != nil, !staging, let manager, manager.navigationIsActive else {
            return false
        }
        let stamp = binding
        return (hostProof?() ?? true) && selected && stamp == binding && deliver != nil
            && manager.navigationIsActive
    }
    // 临时占用期间不应把无法剪枝解释为外部强退。
    package var canInspect: Bool {
        guard let manager, deliver != nil else { return false }
        return !staging && !rendering && !pruning && !changingBinding
            && manager.currentOperation == nil && manager.scheduler.running == nil
            && manager.pendingNative == nil
    }
    package func whenSettled(_ key: UUID, notify: @escaping @MainActor () -> Void) -> Bool {
        guard binding == key, let manager else { return false }
        return manager.scheduler.notifyAfterBatch(for: key) { [weak self] in
            if self?.binding == key { notify() }
        }
    }
    private var pruning = false
    package func prune(_ key: UUID, base: [UUID], to next: [UUID]) -> Bool {
        guard selected, key == binding, !staging, !rendering, !pruning, !changingBinding,
            let manager
        else { return false }
        pruning = true
        defer { pruning = false }
        guard manager.prune(base, to: next) else { return false }
        if binding == key { sync() }
        return true
    }
    package var hostTimeout: TimeInterval { transitionLimit }
    /// 仅本次选中的宿主能读取预提交策略，后台栈不得继承当前转场的约束。
    package var preparingControlledReturn: Bool {
        selected && manager?.pendingUI?.controlsReturn == true
    }
    package var proposedIDs: [UUID]? { manager?.pendingUI?.path }
    package var validateHost: (() -> Bool)?
    package var canConfirm: Bool {
        let stamp = binding, operation = stageID
        guard selected, deliver != nil, validateHost?() ?? true else { return false }
        return selected && binding == stamp && stageID == operation && deliver != nil
    }
    private var stageID: UUID?
    private var staging: Bool { stageID != nil }
    /// 使迟到的异步准备结果失效。完成回调仍负责撤销它自己的候选页面。
    package func abandonStage() { stageID = nil }
    /// 可挂起的预提交与同步的确认分开。只有准备阶段可以等待 UI 转场。
    package var prepareHost: (@MainActor (Any) async throws -> @MainActor (Bool) -> Void)?
    package func stage(_ page: Any) async throws -> @MainActor (Bool) -> Void {
        if let prepareHost {
            guard !staging, let manager, deliver != nil else { throw CancellationError() }
            let id = UUID()
            stageID = id
            let token = binding, generation = manager.contextGeneration
            do {
                let finish = try await prepareHost(page)
                guard stageID == id, binding == token, manager.contextGeneration == generation,
                    deliver != nil
                else {
                    finish(false)
                    throw CancellationError()
                }
                return { [weak self] ok in
                    guard self?.stageID == id else {
                        finish(false)
                        return
                    }
                    finish(ok && self?.binding == token)
                    self?.stageID = nil
                }
            } catch {
                if stageID == id { stageID = nil }
                throw error
            }
        }
        return { _ in }
    }
    public private(set) weak var manager: ModoraManager?
    public private(set) var frame: NavigationProjection?
    private var binding = UUID()
    package var checkpoint: (() -> Void)?
    private var deliver: ((NavigationProjection?) -> Void)?
    public func navigate(_ change: ModuleNavigation) { refresh(force: false) }
    public func navigationPolicyDidChange() { refresh(force: false) }
    private var changingBinding = false
    private var rendering = false
    private var pendingClear: ((NavigationProjection?) -> Void)?
    /// 在本轮交付结束后再清空投影。系统转场、预览工厂与视图生命周期都可能同步触发关闭。
    private func clearProjection() {
        hostProof = { false }
        prepareHost = nil
        validateHost = nil
        checkpoint = nil

        let clear = deliver
        deliver = nil
        frame = nil
        if rendering {
            if let clear { pendingClear = clear }
        } else {
            clear?(nil)
        }
    }
    /// 替换展示端之前先检查新连接。待审时拒绝重绑，旧端仍能主动关闭。
    /// 回调中的 nil 专用于拆除投影，普通空栈仍会交付含空数组的快照。
    public func bind(_ m: ModoraManager, render: @escaping (NavigationProjection?) -> Void) -> UUID?
    {
        guard !pruning, !staging, !changingBinding, !rendering, m.navigator === self,
            m.acceptsInput,
            m.pendingNative == nil,
            manager == nil || manager === m
        else { return nil }
        // 旧连接先撤掉物理投影。绑定令牌独立于页面激活回执。
        changingBinding = true
        defer { changingBinding = false }
        let detach = deliver
        let generation = m.contextGeneration, scene = m.requestedSceneContext
        hostProof = { false }
        prepareHost = nil
        validateHost = nil
        checkpoint = nil

        binding = UUID()
        frame = nil
        deliver = nil
        detach?(nil)
        guard generation == m.contextGeneration, m.acceptsInput, m.pendingNative == nil,
            scene.map({ m.isCurrentScene($0) }) ?? (m.requestedSceneContext == nil)
        else { return nil }
        hostProof = nil
        manager = m
        deliver = render
        m.navigationHostClosed = false
        return binding
    }
    /// 无可用回执时冻结现有投影，不将等待审核误判为退出。
    public func sync() { refresh(force: true) }
    private func refresh(force: Bool) {
        guard selected, let ownerManager = manager, let deliver, !ownerManager.navigationHostClosed,
            ownerManager.pendingNative == nil
        else {
            return
        }
        if ownerManager.presentationID != nil
            && (!ownerManager.canNavigate
                || ownerManager.deliveredPresentationID != ownerManager.presentationID)
        {
            return
        }
        let proposed = NavigationProjection(
            binding: binding,
            snapshot: ownerManager.navigationPathSnapshot,
            controlled: ownerManager.requiresControlledBoundary,
            ids: ownerManager.presentationID.map {
                ownerManager.retainedPresentations.map(\.token) + [$0]
            } ?? []
        )
        guard proposed != frame || (force && !rendering) else { return }
        frame = proposed
        guard !rendering else { return }
        rendering = true
        defer { rendering = false }
        var next = proposed
        while true {
            deliver(next)
            if let clear = pendingClear {
                pendingClear = nil
                clear(nil)
                return
            }
            guard let latest = frame, latest != next else { return }
            next = latest
        }
    }
    /// 只接受当前绑定的严格前缀缩短。实际全退与永久解绑分开处理。
    public func returned(
        _ old: NavigationProjection,
        remaining: [UUID],
        afterTransition: Bool = false
    ) {
        guard selected, old.binding == binding, deliver != nil,
            (old == frame || (afterTransition && frame != nil)), let ownerManager = manager,
            old.snapshot == ownerManager.navigationPathSnapshot, old.snapshot.receipt != nil,
            old.snapshot.receipt == ownerManager.navigationReceipt, remaining.count < old.ids.count,
            old.ids.starts(with: remaining)
        else { return }
        guard let last = remaining.last else {
            departed(old.binding)
            return
        }
        frame = nil
        if !old.snapshot.confirmReturn(to: last, in: ownerManager) { sync() }
    }
    /// 临时拆下 UI，页面仍在当前激活周期中，保留任务、作用域和结果等待者。
    public func pause(_ key: UUID) {
        guard key == binding else { return }
        clearProjection()
    }
    /// 页面全部离栈并不等于导航器被销毁。待清理命令结算后，同一绑定还可打开下一段。
    public func departed(_ key: UUID) {
        if let ownerManager = manager, let retiring = ownerManager.retiredTicket,
            ownerManager.pendingNative == retiring
        {
            return
        }
        guard selected, key == binding, deliver != nil, let ownerManager = manager,
            ownerManager.presentationID != nil
        else {
            return
        }

        frame = nil
        ownerManager.retireNavigationSegment(permanent: false)
    }
    /// 宿主永久销毁，即使普通回执已被消费也可终止本次绑定。旧宿主的迟到关闭无效。
    package func externalExit(_ key: UUID) {
        guard key == binding, let ownerManager = manager else { return }
        guard selected else {
            close(key)
            return
        }
        let guarded =
            ownerManager.requiresControlledBoundary
            || ownerManager.presentation?.navigationPolicy.contentProtection == .protected
        close(key)
        if guarded { ownerManager.reportExternalExit() }
    }
    public func close(_ key: UUID) {
        guard key == binding, let ownerManager = manager else { return }
        binding = UUID()
        changingBinding = true
        defer { changingBinding = false }
        if !selected {
            clearProjection()
            ownerManager.retireInactiveSession(self)
            return
        }
        ownerManager.pendingUI?.abort()
        ownerManager.retireNavigationSegment(permanent: true)
        clearProjection()
    }
}
extension NavigationSession: HostCheckpoint {
    package func checkHost() { if !rendering && !changingBinding { checkpoint?() } }
}
