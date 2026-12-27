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
    private weak var windowScene: UIScene?
    private var connected: SceneContext?
    /// 同一会话可重新创建 UIScene。旧代理收到延迟回调时不能操作新的窗口。
    private var isCurrent: Bool {
        guard let connected else {
            return false
        }
        return modora.isCurrentScene(connected)
    }
    public init(_ modora: ModoraManager) {
        self.modora = modora
    }

    /// 冷启动参数只能消费一次。处理器按需准备，可在窗口尚未活跃时接收业务输入。
    public func connect(_ scene: UIScene, options: UIScene.ConnectionOptions) {
        let id = scene.session.persistentIdentifier
        guard windowScene !== scene || connected == nil else {
            return
        }
        let context = SceneContext(id: id)
        windowScene = scene
        connected = context
        modora.attachScene(context)
        guard isCurrent else {
            return
        }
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
        guard let connected else {
            return
        }
        self.connected = nil
        windowScene = nil
        modora.disconnect(ifCurrent: connected)
    }

    public func open(_ urls: Set<UIOpenURLContext>) {
        guard isCurrent else {
            return
        }
        for context in urls {
            modora.send(.url(context.url))
        }
    }

    public func resume(_ activity: NSUserActivity) {
        guard isCurrent else {
            return
        }
        modora.send(.userActivity(activity))
    }

    public func shortcut(_ item: UIApplicationShortcutItem, completion: @escaping (Bool) -> Void) {
        guard isCurrent else {
            completion(false)
            return
        }
        modora.send(.shortcut(item.type, item.userInfo ?? [:])) {
            completion($0 == .handled || $0 == .newData)
        }
    }

    public func willEnterForeground() {
        guard isCurrent else {
            return
        }
        modora.transition(to: .foregroundInactive)
    }

    public func didBecomeActive() {
        guard isCurrent else {
            return
        }
        modora.transition(to: .foregroundActive)
    }

    public func willResignActive() {
        guard isCurrent else {
            return
        }
        modora.transition(to: .foregroundInactive)
    }

    public func didEnterBackground() {
        guard isCurrent else {
            return
        }
        modora.transition(to: .background)
    }
}
#endif
