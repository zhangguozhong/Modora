import Foundation
import ModoraCore

public enum RouteOrigin: Sendable { case application, deepLink }
public enum RouteIntent: Sendable { case open, back, resolve, perform }
public enum RouteAccessError: Error, Equatable, Sendable {
    case denied, incompatibleDecision, redirectLoop, limitExceeded, timeout, expired
}

/// 仅表示等待条件。不得以用户凭据作为条件名，默认仅保留同来源的最新展示。可通过 coordinate 显式共享条件处理。
public struct RouteRequirement: Hashable, Sendable {
    public let name: String
    public init(_ name: String) { self.name = name }
}

public struct RouteInterceptionContext {
    public let id: UUID
    public let origin: RouteOrigin
    public let intent: RouteIntent
    public let route: (any ModuleRoute)?
    public let destination: ModuleDescriptor
    public let redirects: Int
}
public enum RouteDecision {
    case allow, reject
    case redirect(any ModuleRoute)
    case suspend(RouteRequirement)
}

@MainActor
public protocol RouteInterceptor {
    /// 只做判断，不在这里发起导航。每次恢复或重定向都从首个检查重新开始。
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision
}

/// 仅控制同一窗口内尚未进入事务的普通导航。结果交互、取值和操作不参与排序。
public enum RouteReviewOrder: Sendable {
    /// 与 1.2.0 一致，检查完成即可回队。
    case completionOrder
    /// 允许并行检查，按提交顺序放行。暂停请求暂时让出位置，以便展示登录页。
    case submissionOrder
    /// 新导航替换尚在审核、排队放行或等待凭证的旧导航。
    case latestOnly
}

/// 每次暂停生成独立凭证。只弱引用审核器，不保留路由、页面或业务参数。
@MainActor
public final class RouteSuspension {
    public let requirement: RouteRequirement
    public let requestID: UUID
    private weak var policy: RoutePolicy?
    init(_ key: RouteRequirement, _ id: UUID, _ policy: RoutePolicy) {
        requirement = key
        requestID = id
        self.policy = policy
    }
    @discardableResult
    public func resume() -> Bool { policy?.wake(self, cancel: false) ?? false }
    @discardableResult
    public func cancel() -> Bool { policy?.wake(self, cancel: true) ?? false }
}

/// 仅控制共享条件成功后的恢复时机。普通导航、手动凭证沿用原有窗口策略。
public enum RequirementRecovery: Equatable, Sendable {
    /// 默认使用宿主的导航时机。whenActive 在后台仍只有一个普通等待位。
    case followNavigation
    /// 每个请求独立保留至窗口激活，仍受总时限和前台等待预算约束。
    case waitUntilActive
    /// 恢复时窗口不活跃则终止本次请求。
    case cancel
}

public struct RouteReviewOptions {
    public var requirementRecovery: RequirementRecovery = .followNavigation
    /// 观察共享处理的生命周期。这里的分组标识与单个请求标识相互独立。
    public var observeRequirement: (@MainActor (RequirementEvent) -> Void)?
    var handlers: [RouteRequirement: @MainActor () async throws -> Bool] = [:]

    /// 为某个条件注册共享处理。相同窗口、来源和条件的暂停请求等待同一次操作。
    /// 返回 true 仅触发重新审核，false 表示拒绝。抛出的错误会分别交给各请求。
    /// 宿主负责更新认证状态、响应任务取消和关闭界面，捕获管理器或宿主时应使用弱引用。
    /// 未注册的条件仍然交给 onSuspend。latestOnly 仍可用新的普通导航替换旧请求。
    public mutating func coordinate(
        _ requirement: RouteRequirement,
        perform: @escaping @MainActor () async throws -> Bool
    ) {
        handlers[requirement] = perform
    }

    public var order: RouteReviewOrder = .completionOrder
    public var checkTimeout: TimeInterval = 15
    public var suspensionTimeout: TimeInterval = 120
    /// 外部跳转须由宿主逐跳授权，避免已开放的链接绕过内部页面保护。
    public var permitsExternalRedirect:
        (@MainActor (RouteInterceptionContext, any ModuleRoute) -> Bool)?
    public var observe: (@MainActor (RouteReviewEvent) -> Void)?
    public init() {}
}

extension ModoraManager {
    /// 每个窗口单独设置。替换策略时旧的审核与凭证全部失效。
    public func setRouteInterceptors(
        _ checks: [any RouteInterceptor],
        options: RouteReviewOptions = .init(),
        onSuspend: (@MainActor (RouteSuspension) -> Void)? = nil
    ) {
        guard acceptsInput else { return }
        let prior = commandReview
        commandReview = checks.isEmpty ? nil : RoutePolicy(self, checks, options, onSuspend)
        prior?.invalidate(nil)
    }
}
