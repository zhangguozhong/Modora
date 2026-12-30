import Foundation
import ModoraCore

/// 对外只暴露固定分类，避免业务错误文本携带链接、参数或登录凭据。
public enum RouteReviewFailure: Sendable, Equatable {
    case denied, replaced, cancelled, checkTimeout, suspensionTimeout
    case scheduling(RequestFailure)
    case invalidDecision, redirectLoop, limitExceeded, expired, other
    init(_ error: Error, suspended: Bool) {
        switch error {
        case is CancellationError: self = .cancelled
        case RequestFailure.replaced: self = .replaced
        case let reason as RequestFailure: self = .scheduling(reason)
        case RouteAccessError.timeout: self = suspended ? .suspensionTimeout : .checkTimeout
        case RouteAccessError.denied: self = .denied
        case RouteAccessError.incompatibleDecision: self = .invalidDecision
        case RouteAccessError.redirectLoop: self = .redirectLoop
        case RouteAccessError.limitExceeded: self = .limitExceeded
        case RouteAccessError.expired: self = .expired
        default: self = .other
        }
    }
}

public struct RouteReviewEvent: Sendable {
    public enum State: Sendable {
        case checking, redirected, suspended, resumed, admitted, failed, cancelled
    }
    public let id: UUID
    public let state: State
    public let failure: RouteReviewFailure?
    public let origin: RouteOrigin
}
