#if canImport(UIKit)
import UIKit
import UserNotifications
import ModoraCore
import ModoraService

/// 从 UIKit 定位构造环境时的失败原因。
public enum ModoraSceneError: Error {
    /// 调用方尚未挂载，或在构造期间离开原场景。
    case unattached
    /// 场景未注册、已断开或原连接被替换。
    case disconnected
}

/// 由每个 SceneDelegate 持有一个适配器。场景标识取自真实会话，禁止用全局 keyWindow 猜测目标。
@MainActor
public final class ModoraSceneAdapter {
    // 只按真实窗口场景的对象身份索引。场景和代理都由宿主持有。
    private static let adapters = NSMapTable<UIWindowScene, ModoraSceneAdapter>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .weakMemory
    )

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
        unregister()
        windowScene = scene
        connected = context
        modora.attachScene(context)
        guard isCurrent else {
            return
        }
        if let scene = scene as? UIWindowScene {
            Self.adapters.setObject(self, forKey: scene)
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
        unregister()
        self.connected = nil
        windowScene = nil
        modora.disconnect(ifCurrent: connected)
    }

    private func unregister() {
        guard let scene = windowScene as? UIWindowScene,
            Self.adapters.object(forKey: scene) === self
        else { return }
        Self.adapters.removeObject(forKey: scene)
    }

    /// 从明确指定的场景构造对象。宿主在使用期间应保留返回的作用域。
    public static func make<T>(
        in scene: UIWindowScene,
        _ build: @escaping @MainActor () throws -> T
    ) async throws -> ScopedValue<T> {
        guard let adapter = adapters.object(forKey: scene),
            let connection = adapter.connected, adapter.modora.isCurrentScene(connection)
        else { throw ModoraSceneError.disconnected }
        let generation = adapter.modora.contextGeneration
        let result = try await adapter.modora.make(build)
        // 即使代理和场景对象都未变化，重连后的凭据也不同。
        guard result.isValid, generation == adapter.modora.contextGeneration,
            adapters.object(forKey: scene) === adapter,
            adapter.modora.isCurrentScene(connection)
        else { throw ModoraSceneError.disconnected }
        return result
    }

    /// 仅使用已挂载视图所在的窗口。等待期间跨场景移动时丢弃结果。
    public static func make<T>(
        from view: UIView,
        _ build: @escaping @MainActor () throws -> T
    ) async throws -> ScopedValue<T> {
        guard let scene = view.window?.windowScene else { throw ModoraSceneError.unattached }
        let result = try await make(in: scene, build)
        guard view.window?.windowScene === scene else { throw ModoraSceneError.unattached }
        return result
    }

    /// 不触发控制器加载视图，也不回退到其他活跃窗口。
    public static func make<T>(
        from controller: UIViewController,
        _ build: @escaping @MainActor () throws -> T
    ) async throws -> ScopedValue<T> {
        guard let view = controller.viewIfLoaded else { throw ModoraSceneError.unattached }
        let result = try await make(from: view, build)
        guard controller.viewIfLoaded === view else { throw ModoraSceneError.unattached }
        return result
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
