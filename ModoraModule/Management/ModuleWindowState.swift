import ModoraCore

/// 每个管理器独立持有窗口的校验回调、启动指标与空闲回收计时器。
/// 释放模块时只移除该模块的指标，其他窗口和同窗口其余模块不受影响。
@MainActor
final class ModuleWindowState: ModuleWindow {
    var validationFailure: (@MainActor (ModuleDescriptor, EntryValidationFailure) -> Void)?
    var metrics: [ModuleDescriptor.ID: ModuleStartupMetrics] = [:]
    var timer: IdleReclamationTimer?
    func discardMetrics(_ id: ModuleDescriptor.ID) {
        metrics[id] = nil
    }
}

extension ModoraManager {
    /// 首次创建实例或查询指标时才分配窗口状态，不保存管理器的反向引用。
    var moduleWindowState: ModuleWindowState {
        if let state = capabilities.moduleWindow as? ModuleWindowState {
            return state
        }
        let state = ModuleWindowState()
        capabilities.moduleWindow = state
        return state
    }
}
