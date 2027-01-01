import Foundation

/// 各个功能包只扩展同一个管理器，不创建平行的窗口队列或独立的提交点。
/// Module 与 Router 必须同时提供展示协议的遵循，静态链接时该引用也会保留展示实现。
/// 协议仅在包内可见，Core 不引用下游类型。查询结果不保存到实例，避免管理器自引用。
@MainActor
package protocol ModuleOperations: PresentationOperations {
    func releaseBatch(_ ordered: [ModuleDescriptor])
    func releaseInstance(_ item: ModuleDescriptor)
    func prewarm(_ policy: ModuleLaunchPolicy)
    func prewarmScene(_ policy: ModuleLaunchPolicy, generation: UUID) async
    func resumeSession() async
    func registerLaunchTask(_ type: Any.Type)
    /// 仅跨子应用展示时调用，校验协议与执行细节由 Module 持有。
    func requiresEntryCheck(_ item: ModuleDescriptor) -> Bool
    func validateEntry(
        _ app: any ApplicationEntry,
        item: ModuleDescriptor,
        route: (any ModuleRoute)?,
        transaction: OperationTransaction
    ) async throws
    func notifyTermination()
    func broadcast(_ transition: ModuleTransition)
    @discardableResult
    func dispatchLifecycleEvent(_ event: ModuleLifecycleEvent, to item: ModuleDescriptor) -> UInt64?
    func resolveModuleInstance(
        for item: ModuleDescriptor,
        transaction: OperationTransaction
    ) throws -> any ApplicationModule

    func processReclamation(_ trigger: ReclamationTrigger)
    func reclaimUnusedModules(underMemoryPressure pressure: Bool)
}

/// Router 按窗口创建目录。目录可重建，业务路由始终通过同一个窗口队列执行。
@MainActor
package protocol RoutingOperations: PresentationOperations {
    func presentRoute(_ route: any ModuleRoute) async
}

/// 模块首页和独立路由共用展示实现。纯服务客户端无需链接展示代码。
@MainActor
package protocol PresentationOperations: AnyObject {
    func activate(
        _ item: ModuleDescriptor,
        intent: ActivationIntent,
        destination: ModuleDestination?
    ) async
    func exitModule(_ item: ModuleDescriptor)
    func notifyNavigator(after command: OperationCommand)
}

/// 窗口持有的缓存。解除绑定时把资源交给退出流程，异步事件结束后再释放。
@MainActor
package protocol ServiceCache: AnyObject {
    var cachedCount: Int {
        get
    }
    func detach(_ owner: ObjectIdentifier) -> [ObjectIdentifier: Any]?
    func resetSession(to generation: UUID)
}

/// 应用上下文只负责触发回收，租约与跨窗口依赖校验由服务包实现。
@MainActor
package protocol SharedServiceCache: AnyObject {
    func releaseUnused()
}

extension ModoraManager {
    package var moduleOperations: (any ModuleOperations)? {
        capabilities.module?(self)
    }
    package var routingOperations: (any RoutingOperations)? {
        capabilities.routing?(self)
    }
    package var presentationOperations: (any PresentationOperations)? {
        capabilities.presentation?(self)
    }
    /// 显式传入不具备启动能力的模块时必须报错，禁止将缺失的模块当作独立页面处理。
    package func requireModules() throws -> any ModuleOperations {
        guard let driver = moduleOperations else {
            throw ModoraError.moduleNotFound(ApplicationModule.self)
        }
        return driver
    }
    package func beginActivation(_ item: ModuleDescriptor, intent: ActivationIntent) async {
        guard let driver = presentationOperations else {
            reportError(.moduleNotFound(item.type))
            return
        }
        await driver.activate(item, intent: intent, destination: nil)
    }
}

/// 状态机属于窗口，实例回调属于模块。未选用模块时窗口仍正常维护连接代次。
package enum ModuleTransition {
    case launched
    case protectedData(Bool)
    case timeChanged
    case connected(SceneContext)
    case resignActive, disconnect, background, foreground, active
}

/// 队列只关心取消和执行。处理者匹配、超时、异步清理均在 Module 中完成。
@MainActor
package protocol ScheduledEvent: AnyObject {
    func finish(_ reason: EventResult)
    func execute(in manager: ModoraManager) async
}

@MainActor
package protocol EventState: AnyObject {
    var outstandingTasks: [ObjectIdentifier: [TimeInterval]] {
        get
    }
    func cancel(generation: UUID)
    func cancel(_ id: ObjectIdentifier)
    func isBusy(_ id: ObjectIdentifier) -> Bool
    func checkDeadline(_ id: UUID) -> Bool
}
