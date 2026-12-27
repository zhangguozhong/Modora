#if canImport(UIKit)
import UIKit
import UserNotifications
#if !MODORA_COCOAPODS
import ModoraCore
#endif

/// 由每个 SceneDelegate 持有一个适配器。场景标识取自真实会话，禁止用全局 keyWindow 猜测目标。
@MainActor
public final class ModoraSceneAdapter {
    public let modora: ModoraManager
    private var connected: String?
    public init(_ modora: ModoraManager) {
        self.modora = modora
    }

    /// 冷启动参数只能消费一次。处理器按需准备，可在窗口尚未活跃时接收业务输入。
    public func connect(_ scene: UIScene, options: UIScene.ConnectionOptions) {
        let id = scene.session.persistentIdentifier
        guard connected != id else {
            return
        }
        connected = id
        modora.connect(SceneContext(id: id))
        open(options.urlContexts)
        for activity in options.userActivities {
            resume(activity)
        }
        if let item = options.shortcutItem {
            shortcut(item) { _ in
            }
        }
        if let response = options.notificationResponse {
            modora.receiveNotificationResponse(
                requestID: response.notification.request.identifier,
                deliveredAt: response.notification.date,
                action: response.actionIdentifier,
                payload: response.notification.request.content.userInfo
            )
        }
    }

    public func disconnect() {
        connected = nil
        modora.disconnect()
    }

    public func open(_ urls: Set<UIOpenURLContext>) {
        for context in urls {
            modora.send(.url(context.url))
        }
    }

    public func resume(_ activity: NSUserActivity) {
        modora.send(.userActivity(activity))
    }

    public func shortcut(_ item: UIApplicationShortcutItem, completion: @escaping (Bool) -> Void) {
        modora.send(.shortcut(item.type, item.userInfo ?? [:])) {
            completion($0 == .handled || $0 == .newData)
        }
    }

    public func willEnterForeground() {
        modora.transition(to: .foregroundInactive)
    }

    public func didBecomeActive() {
        modora.transition(to: .foregroundActive)
    }

    public func willResignActive() {
        modora.transition(to: .foregroundInactive)
    }

    public func didEnterBackground() {
        modora.transition(to: .background)
    }
}
#endif
