#if canImport(UIKit)
import UIKit
import UserNotifications
import BackgroundTasks
#if !MODORA_COCOAPODS
import ModoraCore
#endif

/// 每个进程由宿主持有一个实例。只负责程序级事件，不占用系统 delegate 属性。
/// 若宿主已有推送 SDK 或后台任务调度器，只转发需要 Modora 处理的回调。
@MainActor
public final class ModoraApplicationAdapter {
    public let modora: ModoraManager
    private var context: ApplicationContext {
        modora.applicationContext
    }

    public init(context: ApplicationContext? = nil) {
        modora = ModoraManager(applicationContext: context)
    }

    public func willFinishLaunching() {
        context.registerLaunchTasks(in: modora)
    }

    public func didFinishLaunching(_ application: UIApplication) {
        context.protectedDataChanged(application.isProtectedDataAvailable)
        context.didFinishLaunching(in: modora)
    }

    public func willTerminate() {
        context.willTerminate()
    }

    public func protectedDataChanged(_ available: Bool) {
        context.protectedDataChanged(available)
    }

    public func significantTimeDidChange() {
        context.significantTimeDidChange()
    }

    public func didRegister(_ token: Data) {
        modora.send(.deviceToken(token))
    }

    public func registrationFailed(_ error: Error) {
        modora.send(.registrationFailed(error))
    }

    /// 所有业务结果汇总后再调用系统 completion。宿主可以根据剩余执行时间缩短预算。
    public func remoteNotification(
        _ payload: [AnyHashable: Any],
        timeout: TimeInterval? = nil,
        completion: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        modora.send(.remoteNotification(payload), timeout: timeout) { result in
            switch result {
            case .newData: completion(.newData)
            case .unhandled, .handled: completion(.noData)
            default: completion(.failed)
            }
        }
    }

    public func notificationResponse(
        _ response: UNNotificationResponse,
        completion: @escaping () -> Void
    ) {
        modora.receiveNotificationResponse(
            requestID: response.notification.request.identifier,
            deliveredAt: response.notification.date,
            action: response.actionIdentifier,
            payload: response.notification.request.content.userInfo
        ) { _ in
            completion()
        }
    }

    /// 前台展示策略属于宿主，框架只把业务结果交给唯一决策闭包。
    public func foregroundNotification(
        _ notification: UNNotification,
        decide: @escaping (EventResult) -> UNNotificationPresentationOptions,
        completion: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        modora.send(.foregroundNotification(notification.request.content.userInfo)) {
            completion(decide($0))
        }
    }

    /// 任务注册和授权由宿主控制。系统过期与业务完成共用同一条完成路径。
    public func run(_ task: BGTask, timeout: TimeInterval) {
        var completed = false
        let id = modora.send(.backgroundTask(task.identifier), timeout: timeout) { result in
            completed = true
            task.expirationHandler = nil
            task.setTaskCompleted(success: result == .handled || result == .newData)
        }
        guard !completed else {
            return
        }
        task.expirationHandler = { [weak modora] in
            Task { @MainActor in
                modora?.cancelEvent(id)
            }
        }
    }

    private let sessions = BackgroundSessionCoordinator()
    public func backgroundSession(_ identifier: String, completion: @escaping () -> Void) {
        _ = beginBackgroundSession(identifier, completion: completion)
    }

    /// 现有按标识转发的入口仍可使用。同一标识可能重叠时，保存此令牌并在排空时传回。
    @discardableResult
    public func beginBackgroundSession(
        _ identifier: String,
        completion: @escaping () -> Void
    ) -> UUID {
        sessions.begin(identifier, completion: completion) { accept in
            modora.send(.backgroundSession(identifier)) { result in
                accept(result == .handled || result == .newData)
            }
        }
    }

    public func finishBackgroundSession(_ identifier: String) {
        sessions.finish(identifier, batch: nil)
    }

    public func finishBackgroundSession(_ identifier: String, batch: UUID) {
        sessions.finish(identifier, batch: batch)
    }
}
#endif
