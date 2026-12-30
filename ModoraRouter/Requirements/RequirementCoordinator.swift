import Foundation
import ModoraCore

/// 每个窗口的每份策略独享一个协调器。仅合并条件处理，不合并请求、事务或结果。
/// 同一业务条件若来自不同页面或不同外部解析器，必须独立处理。
@MainActor
final class RequirementCoordinator {
    struct Key: Hashable, Sendable {
        let requirement: RouteRequirement
        let resolver: UUID?
        let page: UUID?
    }

    /// 仅保存请求标识，避免一个不响应取消的登录流程长期持有页面、路由和参数。
    @MainActor
    private final class Group {
        let id = UUID()
        let start = ProcessInfo.processInfo.systemUptime
        var members: Set<UUID> = []
        var task: Task<Void, Never>?
    }

    private var groups: [Key: Group] = [:]
    private let budget: ReviewTaskBudget
    private let observer: (@MainActor (RequirementEvent) -> Void)?

    init(budget: ReviewTaskBudget, observer: (@MainActor (RequirementEvent) -> Void)?) {
        self.budget = budget
        self.observer = observer
    }

    /// 只在状态变更后异步通知，观察器不能在分组更新过程中重入。
    private func emit(
        _ group: Group,
        _ state: RequirementEvent.State,
        _ failure: RouteReviewFailure? = nil
    ) {
        guard let observer else { return }
        let event = RequirementEvent(
            id: group.id,
            state: state,
            count: group.members.count,
            duration: ProcessInfo.processInfo.systemUptime - group.start,
            failure: failure
        )
        Task { @MainActor in observer(event) }
    }

    /// 相同条件在完成之前只启动一次。每个请求有自己的暂停预算，加入不会延长旧请求的期限。
    func join(
        _ key: Key,
        id: UUID,
        limit: Int,
        perform: @escaping @MainActor () async throws -> Bool,
        complete: @escaping @MainActor (Set<UUID>, Result<Bool, Error>) -> Void
    ) throws {
        if let existing = groups[key] {
            existing.members.insert(id)
            emit(existing, .joined)
            return
        }
        guard budget.acquire(limit) else { throw RequestFailure.capacity }
        let group = Group()
        group.members.insert(id)
        groups[key] = group
        emit(group, .started)
        group.task = Task { @MainActor [weak self, weak group, budget] in
            defer { budget.release() }
            let outcome: Result<Bool, Error>
            do {
                guard self != nil, group != nil else { return }
                try Task.checkCancellation()
                // 与审核器同样限制写权限。宿主可操作自己的登录 UI，不允许绕过审核重新提交导航。
                let result = try await SceneOrigin.$reviewing.withValue(true) {
                    try await perform()
                }
                try Task.checkCancellation()
                outcome = .success(result)
            } catch { outcome = .failure(error) }
            // 先解绑后通知。相同条件可能已创建新组，已取消的旧任务绝不能唤醒新请求。
            guard let self, let group, self.groups[key] === group else { return }
            self.groups[key] = nil
            switch outcome {
            case .success(true): self.emit(group, .completed)
            case .success(false): self.emit(group, .denied, .denied)
            case .failure(let error):
                let reason = RouteReviewFailure(error, suspended: true)
                self.emit(group, reason == .cancelled ? .cancelled : .failed, reason)
            }
            complete(group.members, outcome)
        }
    }

    /// 单个请求超时、撤销或被替换时不影响其他成员。最后一名退出才取消宿主任务。
    func leave(_ key: Key, id: UUID, reason: RouteReviewFailure?) {
        guard let group = groups[key], group.members.remove(id) != nil else { return }
        guard group.members.isEmpty else {
            emit(group, .left, reason)
            return
        }
        emit(group, .cancelled, reason)
        groups[key] = nil
        // 取消处理器在取消方的上下文同步运行，不能继承当前窗口的写权限。
        SceneOrigin.$reviewing.withValue(true) { group.task?.cancel() }
    }

    deinit {
        let remaining = groups
        if !remaining.isEmpty {
            Task { @MainActor in
                SceneOrigin.$reviewing.withValue(true) {
                    for group in remaining.values { group.task?.cancel() }
                }
            }
        }
    }
}
