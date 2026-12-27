import Foundation

/// 区分只退出登录和清空整个窗口。后者同时释放跨会话的模块及服务租约。
enum ResetScope {
    case session, allInstances
}

/// 内存压力必须逐次通知业务，普通回收允许合并相邻请求。
enum ReclamationTrigger {
    case routine, memoryPressure
}

/// 所有修改窗口状态的异步操作经过同一个队列，参数保留提交时的业务语义。
enum ModuleCommand {
    case startSession
    case lifecycle(LifecycleChange, UUID)
    case event(EventDelivery)
    case start(ModuleDescriptor)
    case prewarm(ModuleDescriptor)
    case open(ModuleDescriptor)
    case route(any ModuleRoute)
    case back
    case destroy(ModuleDescriptor)
    case reset(ResetScope)
    case pause(Bool)
    case unload(ModuleDescriptor, ModuleUnloadPolicy)
    case enable(ModuleDescriptor)
    case sweep(ReclamationTrigger)
}
