import Foundation
import ModoraCore

/// 将拦截器返回值转换为放行、拒绝、重定向或等待。
extension RoutePolicy {
    func apply(
        _ decision: RouteDecision,
        _ context: RouteInterceptionContext,
        _ flow: RouteReview
    ) {
        flow.task = nil
        signal()
        let request = flow.request
        request.expireIfNeeded()
        guard let manager, valid(flow) else {
            request.reject(RouteAccessError.expired)
            return
        }
        // 跨越失活边界的异步决策不可再用于展示。若窗口已重新激活，也必须从头检查。
        if flow.invalidatedCheck {
            flow.invalidatedCheck = false
            if !parkIfNeeded(flow, manager) { enqueue(flow) }
            return
        }
        if request.fallback != nil {
            guard case .allow = decision else {
                request.reject(RouteAccessError.incompatibleDecision)
                return
            }
        }
        switch decision {
        case .allow:
            flow.approved = true
            enqueue(flow)
        case .reject: request.reject(RouteAccessError.denied)
        case .redirect(let next):
            guard !request.hasEvents, case .route(let old, let source) = flow.command,
                !(old is any ResultRoute),
                !(next is any ResultRoute)
            else {
                request.reject(RouteAccessError.incompatibleDecision)
                return
            }
            guard
                context.origin != .deepLink
                    || SceneOrigin.$reviewing.withValue(
                        true,
                        operation: { options.permitsExternalRedirect?(context, next) == true }
                    )
            else {
                request.reject(RouteAccessError.denied)
                return
            }
            guard flow.visited.insert(ObjectIdentifier(type(of: next))).inserted else {
                request.reject(RouteAccessError.redirectLoop)
                return
            }
            guard request.depth < manager.configuration.navigation.maximumNavigationHops - 1 else {
                request.reject(RouteAccessError.limitExceeded)
                return
            }
            // 先解析新目标，卸载命令即使在回队之前到达也能撤销整条链。
            do {
                let match = try manager.catalog.routes.lookup(type(of: next)).get()
                guard match.destination.supports(.open) else {
                    throw RouteAccessError.incompatibleDecision
                }
                flow.affected.insert(match.registration.id)
                if let id = match.source { flow.affected.insert(id) }
            } catch {
                request.reject(error)
                return
            }
            request.depth += 1
            flow.redirects += 1
            flow.command = .route(next, source)
            emit(request, .redirected)
            enqueue(flow)
        case .suspend(let key):
            let handler = options.handlers[key]
            let allowed: Bool
            switch flow.command {
            case .route: allowed = true
            case .back:
                allowed =
                    request.destinationID != nil && manager.retentionDepth > 0
                    && request.nativeReceipt == nil
            default: allowed = false
            }
            guard allowed, suspended != nil || handler != nil, !key.name.isEmpty
            else {
                request.reject(RouteAccessError.incompatibleDecision)
                return
            }
            // 宿主报告成功后，若重新审核仍要求同一条件，则安全拒绝，避免反复弹出登录界面。
            guard !flow.completedRequirements.contains(key) else {
                request.reject(RouteAccessError.denied)
                return
            }
            guard flow.resumptions < manager.configuration.navigation.maximumNavigationHops else {
                request.reject(RouteAccessError.limitExceeded)
                return
            }
            // 本轮判断读取了旧的权限快照。只重审一次，不复用其他请求的授权结论。
            if handler != nil && flow.changedDuringCheck.contains(key) {
                flow.recoveringShared = true
                flow.completedRequirements.insert(key)
                flow.resumptions += 1
                if !parkIfNeeded(flow, manager) { enqueue(flow) }
                return
            }
            flow.recoveringShared = false
            if handler == nil {
                for prior in active.values
                where prior.ticket?.requirement == key
                    && prior.request.sourceGroup == request.sourceGroup
                    && prior.source?.token == flow.source?.token
                {
                    // 以首次提交顺序决定替换关系，慢检查不能覆盖后来提交的等待。
                    if prior.request.sequence > request.sequence {
                        request.reject(RequestFailure.replaced)
                        return
                    }
                    prior.request.reject(RequestFailure.replaced)
                }
            }
            let handle = RouteSuspension(key, request.id, self)
            flow.ticket = handle
            request.waitForReview(
                options.suspensionTimeout,
                phase: .suspension,
                error: RouteAccessError.timeout
            )
            request.expireIfNeeded()
            guard !request.done else { return }
            emit(request, .suspended)
            advance()
            if let handler, let coordinator {
                let group = RequirementCoordinator.Key(
                    requirement: key,
                    resolver: request.sourceGroup,
                    page: flow.source?.token
                )
                flow.sharedKey = group
                do {
                    try coordinator.join(
                        group,
                        id: request.id,
                        limit: manager.configuration.taskLimits.perWindow,
                        perform: handler
                    ) { [weak self] ids, result in
                        self?.finishGroup(group, ids: ids, result: result)
                    }
                } catch { request.reject(error) }
            } else {
                suspended?(handle)
            }
        }
    }

}
