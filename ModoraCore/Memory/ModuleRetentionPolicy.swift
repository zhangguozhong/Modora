import Foundation

/// 控制闲置实例何时释放。活动页面和仍被依赖的模块优先保留。
public enum ModuleRetentionPolicy: Equatable {
    /// 不参与自动回收，仍可显式销毁或卸载。
    case permanent

    /// 页面退出后，若无使用者则可回收。
    case afterExit

    /// 闲置指定秒数后释放，计时基于单调时钟。
    case idle(seconds: TimeInterval)

    /// 默认策略，仅在内存压力事件到达时自动回收。
    case memoryPressure

    /// 根据容器记录的依赖关系回收，不读取 Swift ARC 的引用计数。
    case whenUnused
}
