/// 仅保存窗口内部的实例附属信息。公开实例和状态仍由管理器的 @Published 唯一持有，
/// 避免同步两份字典，并保留 Combine 在属性写入之前发送通知的语义。
@MainActor
package struct ModuleStorage {
    package var cleanup: [ModuleDescriptor.ID: CleanupActions] = [:]
    /// 依赖顺序由依赖图决定，创建顺序只用于同组排序和事务回滚的检查点。
    package var creationOrder: [ModuleDescriptor] = []
    /// 宿主显式启动的模块即使暂时没有消费者也不能自动销毁。
    package var pinned = Set<ModuleDescriptor.ID>()
}
