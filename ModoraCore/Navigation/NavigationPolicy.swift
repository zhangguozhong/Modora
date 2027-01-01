import Foundation

/// 只描述被覆盖时能否提供无副作用的公开预览，不授予页面操作权限。
public enum ContentProtection: Sendable, Equatable {
    case standard
    case protected
}

/// 原生手势不能可靠拦截离开操作时，reviewFirst 要求宿主改用受控返回。
public enum BackBehavior: Sendable, Equatable {
    case automatic
    case reviewFirst
}

/// 每次访问只保存值策略，不保存当时的登录状态。恢复时必须重新审核实际权限。
public struct NavigationPolicy: Sendable, Equatable {
    public let contentProtection: ContentProtection
    public let backBehavior: BackBehavior
    public init(
        contentProtection: ContentProtection = .protected,
        backBehavior: BackBehavior = .automatic
    ) {
        self.contentProtection = contentProtection
        self.backBehavior = backBehavior
    }
    /// 允许静态预览。业务页面本身仍只在正式激活后拥有操作权限。
    public static let standard = Self(contentProtection: .standard)
    /// 敏感页面默认先审核再离开。
    public static let protected = Self(backBehavior: .reviewFirst)
    /// 公开内容也可要求离开确认，例如尚未保存的编辑页。
    public static let requiresReview = Self(
        contentProtection: .standard,
        backBehavior: .reviewFirst
    )

    func combining(_ other: Self?) -> Self {
        guard let other else { return self }
        return Self(
            contentProtection: contentProtection == .protected
                || other.contentProtection == .protected ? .protected : .standard,
            backBehavior: backBehavior == .reviewFirst || other.backBehavior == .reviewFirst
                ? .reviewFirst : .automatic
        )
    }
}

/// 路由可选遵循。没有声明时保留旧版的受保护占位及自动返回行为。
@MainActor
public protocol NavigationPolicyProviding {
    var navigationPolicy: NavigationPolicy { get }
}

/// 同一目标可能出现多次，按访问标识判断每个即将移除的页面。轻量历史不持有业务对象。
public struct BackContext {
    public let sourceID: UUID
    public let destinationID: UUID
    public let sourcePage: Any?
    public let route: (any ModuleRoute)?
}

/// 只传递一次失败的值信息，不把旧页面、参数、回调或权限带进安全入口。
public struct NavigationFallbackContext: Sendable {
    public let receipt: UUID
    public let failure: RequestFailure?
    public let cancelled: Bool
}

/// 回退在清空后的空态生效。新请求即使尚未提交也要让旧回退失效。
package struct FallbackStamp: Equatable {
    let generation: UUID
    let activation: UUID
    let sequence: UInt64
}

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

    /// 系统返回菜单允许越过中间页面，因此一次检查所有可离开的访问。根页本身不会被退到根的操作移除。
    public var allowsNativeBack: Bool {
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
            || history.entries.contains { $0.policy.backBehavior == .reviewFirst }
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
