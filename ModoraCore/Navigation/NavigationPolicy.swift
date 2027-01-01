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
