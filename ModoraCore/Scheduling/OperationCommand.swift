import Foundation

/// 区分只退出登录和清空整个窗口。后者同时释放跨会话的模块及服务租约。
package enum ResetScope {
    case session, allInstances
}

/// 内存压力必须逐次通知业务，普通回收允许合并相邻请求。
package enum ReclamationTrigger {
    case routine, memoryPressure
}

/// 所有修改窗口状态的异步操作经过同一个队列，参数保留提交时的业务语义。
package enum OperationCommand {
    // 以下请求携带等待者。重置只能使它们失效，不能丢弃，否则 continuation 永远不会恢复。
    case resolveService(@MainActor () async -> Void)
    case resolveRoute(@MainActor () async -> Void)
    case performAction(@MainActor () async -> Void)
    // 已合并的释放批次不需要每次额外分配闭包。
    case releaseScopes
    case startSession
    case lifecycle(LifecycleChange, UUID)
    case event(any ScheduledEvent)
    case start(ModuleDescriptor)
    case prewarm(ModuleDescriptor)
    case open(ModuleDescriptor)
    case route(any ModuleRoute, ModuleRouter? = nil)
    case dismiss(UUID)
    case back
    case destroy(ModuleDescriptor)
    case reset(ResetScope)
    case pause(Bool)
    case unload(ModuleDescriptor, ModuleUnloadPolicy)
    case enable(ModuleDescriptor)
    case sweep(ReclamationTrigger)
}
