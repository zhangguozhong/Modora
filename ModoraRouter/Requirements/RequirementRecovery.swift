import Foundation
import ModoraCore

extension RoutePolicy {
    /// 以原始提交顺序恢复，后续执行仍由窗口自己的排序策略决定。
    /// 逐项校验截止时间与来源，任意一个请求失效都不应中止其他成员。
    func finishGroup(
        _ key: RequirementCoordinator.Key,
        ids: Set<UUID>,
        result: Result<Bool, Error>
    ) {
        // 仅标记尚在审核的同源请求。一次性标记随请求释放，解析器与来源页面绝不跨组传播。
        if case .success(true) = result {
            for item in active.values
            where item.task != nil && item.request.sourceGroup == key.resolver
                && item.source?.token == key.page
            {
                item.changedDuringCheck.insert(key.requirement)
            }
        }
        let waiting = ids.compactMap { active[$0] }.sorted {
            $0.request.sequence < $1.request.sequence
        }
        for flow in waiting {
            guard flow.sharedKey == key, let ticket = flow.ticket else { continue }
            flow.sharedKey = nil
            flow.request.expireIfNeeded()
            guard !flow.request.done else { continue }
            switch result {
            case .success(true):
                flow.recoveringShared = true
                flow.completedRequirements.insert(key.requirement)
                if let manager, parkIfNeeded(flow, manager) { continue }
                if !wake(ticket, cancel: false) { flow.request.reject(RouteAccessError.expired) }
            case .success(false): flow.request.reject(RouteAccessError.denied)
            case .failure(let error): flow.request.reject(error)
            }
        }
    }

    /// 保留已有凭证和原请求，避免把整批恢复请求同时压入 Core 的单个导航等待位。
    /// 已回队的请求失活后要撤销放行结果，激活后重新跑完整审核。
    func parkIfNeeded(_ flow: RouteReview, _ manager: ModoraManager) -> Bool {
        guard options.requirementRecovery != .followNavigation, !manager.navigationIsActive else {
            return false
        }
        guard options.requirementRecovery == .waitUntilActive, !manager.isPaused,
            !manager.isDisconnected
        else {
            flow.request.reject(CancellationError())
            return true
        }
        flow.waitingActivation = true
        flow.deferred = true
        flow.approved = false
        flow.waitingTurn = false
        flow.request.waitForReview(
            manager.configuration.timeout.navigationDeferral,
            phase: .activation,
            error: RequestFailure.activationTimeout
        )
        flow.request.expireIfNeeded()
        advance()
        return true
    }

    /// 立即撤销旧批准。尚在执行的检查返回后再重审，避免同一请求同时存在两个检查任务。
    /// 已经回队的命令交由 admits 消费，重复发送会导致同一请求展示两次。
    func willDeactivate() {
        guard let manager, options.requirementRecovery != .followNavigation else { return }
        let affected = active.values.filter { $0.recoveringShared && !$0.waitingActivation }
        for flow in affected where !flow.request.done {
            if options.requirementRecovery == .cancel {
                flow.request.reject(CancellationError())
            } else if flow.task != nil {
                flow.invalidatedCheck = true
            } else if flow.waitingTurn {
                _ = parkIfNeeded(flow, manager)
            } else {
                flow.approved = false
            }
        }
    }

    /// 每项独立检查期限、代次、来源和模块可用性。前一项失效不会阻止同批其他请求。
    func didActivate() {
        guard manager?.navigationIsActive == true else { return }
        for flow in active.values.filter({ $0.waitingActivation }).sorted(by: {
            $0.request.sequence < $1.request.sequence
        }) {
            flow.request.expireIfNeeded()
            guard !flow.request.done else { continue }
            flow.waitingActivation = false
            flow.deferred = false
            if let ticket = flow.ticket {
                if !wake(ticket, cancel: false) { flow.request.reject(RouteAccessError.expired) }
            } else {
                enqueue(flow)
            }
        }
    }

    func wake(_ handle: RouteSuspension, cancel: Bool) -> Bool {
        guard manager?.acceptsInput == true, let flow = active[handle.requestID],
            flow.ticket === handle
        else { return false }
        flow.request.expireIfNeeded()
        guard valid(flow) else {
            flow.request.reject(RouteAccessError.expired)
            return false
        }
        flow.ticket = nil
        if cancel {
            flow.request.reject(CancellationError())
        } else {
            flow.resumptions += 1
            emit(flow.request, .resumed)
            enqueue(flow)
        }
        return true
    }
}
