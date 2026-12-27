import Foundation

/// UI 无关的业务输入。系统代理对象和 completion 不交给业务模块持有。
public enum SystemEvent {
    case url(URL)
    case userActivity(NSUserActivity)
    case shortcut(String, [String: Any])
    case deviceToken(Data)
    case registrationFailed(Error)
    case remoteNotification([AnyHashable: Any])
    case notificationResponse(String, [AnyHashable: Any])
    case foregroundNotification([AnyHashable: Any])
    case backgroundSession(String)
    case backgroundTask(String)

    /// 只有明确允许多个订阅者的事件才进行聚合，定向事件必须有唯一最高优先级处理者。
    var broadcast: Bool {
        switch self {
        case .deviceToken, .registrationFailed, .remoteNotification: return true
        default: return false
        }
    }

    @MainActor
    func supports(_ type: any SystemEventHandling.Type) -> Bool {
        switch self {
        case .url: return type is any URLHandling.Type
        case .userActivity: return type is any UserActivityHandling.Type
        case .shortcut: return type is any ShortcutHandling.Type
        case .deviceToken, .registrationFailed, .remoteNotification:
            return type is any RemoteNotificationHandling.Type
        case .foregroundNotification, .notificationResponse:
            return type is any NotificationResponseHandling.Type
        case .backgroundSession: return type is any BackgroundSessionHandling.Type
        case .backgroundTask: return type is any BackgroundTaskHandling.Type
        }
    }
}

public enum EventResult: Sendable, Equatable {
    case unhandled
    case handled
    case newData
    case failed
    case timedOut
    case cancelled
    case ambiguous
}

/// 通过静态匹配判断是否需要唤醒模块。匹配函数应为无副作用的同步判断。
/// 处理函数可以等待网络请求，须响应取消。返回值由适配层转换成各系统 API 的结果。
@MainActor
public protocol SystemEventHandling: AnyObject {
    static var eventPriority: Int {
        get
    }

    static func accepts(_ event: SystemEvent) -> Bool
    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult
}

public extension SystemEventHandling {
    static var eventPriority: Int {
        0
    }
}

public protocol URLHandling: SystemEventHandling {}

public protocol UserActivityHandling: SystemEventHandling {}

public protocol ShortcutHandling: SystemEventHandling {}

public protocol RemoteNotificationHandling: SystemEventHandling {}

public protocol NotificationResponseHandling: SystemEventHandling {}

public protocol BackgroundSessionHandling: SystemEventHandling {}

public protocol BackgroundTaskHandling: SystemEventHandling {}
