import Foundation

/// 进程事件与共享工厂的边界。默认共享，可注入独立对象隔离测试、不同账户或多个宿主。
/// 只弱引用窗口，避免应用上下文延长窗口和导航历史的生命周期。
@MainActor
public final class ApplicationContext {
    public static let shared = ApplicationContext()
    public init() {}
    public private(set) var hasLaunched = false
    public private(set) var isProtectedDataAvailable: Bool?
    lazy var responses = NotificationResponseCoordinator()
    private var terminated = false
    private var registered = Set<ObjectIdentifier>()
    private let managers = WeakManagerStore()
    private var monitor: MemoryPressureObserver?
    // 由上下文拥有，禁止跨账号或独立宿主共享未提交对象。
    let serviceStore = ApplicationServiceStore()

    func attach(_ manager: ModoraManager) {
        managers.add(manager)
        if monitor == nil {
            monitor = MemoryPressureObserver { [weak self] in
                self?.memoryWarning()
            }
        }
    }

    /// 应用主动停止且所有窗口释放后，可清理不再使用的进程级缓存。
    public func releaseUnusedServices() {
        serviceStore.releaseUnused()
    }

    public func registerLaunchTasks(in manager: ModoraManager) {
        guard manager.applicationContext === self else {
            return
        }
        for item in manager.modules where !manager.disabledModuleIDs.contains(item.id) {
            guard let task = item.launchTask,
                registered.insert(item.id).inserted
            else {
                continue
            }
            task.registerAtLaunch()
        }
    }

    /// 由唯一的进程管理器执行启动预热。已连接窗口只接收状态通知。
    public func didFinishLaunching(in manager: ModoraManager) {
        guard manager.applicationContext === self, !hasLaunched else {
            return
        }
        registerLaunchTasks(in: manager)
        hasLaunched = true
        for target in managers.allObjects {
            target.receive(.launched)
        }
        manager.prewarm(.applicationLaunch)
    }

    public func willTerminate() {
        guard !terminated else {
            return
        }
        terminated = true
        // 系统可能立即停止进程，不能依赖队列稍后执行，也不能依赖一定收到本事件。
        for manager in managers.allObjects {
            manager.notifyTermination()
        }
    }

    public func memoryWarning() {
        for manager in managers.allObjects {
            manager.handleMemoryPressure()
        }
    }

    public func significantTimeDidChange() {
        for manager in managers.allObjects {
            manager.receive(.timeChanged)
        }
    }

    public func protectedDataChanged(_ available: Bool) {
        guard isProtectedDataAvailable != available else {
            return
        }
        isProtectedDataAvailable = available
        for manager in managers.allObjects {
            manager.receive(.protectedData(available))
        }
    }
}
