import Foundation
import ModoraCore

/// 单个模块最近一次成功启动的各阶段墙钟耗时，单位为秒。使用单调时钟，
/// 不包括等待上游模块、页面渲染和导航动画。totalDuration 与 startupDurations 一致。
public struct ModuleStartupMetrics: Sendable {
    package init(
        preparationDuration: TimeInterval,
        creationDuration: TimeInterval,
        lifecycleDuration: TimeInterval,
        totalDuration: TimeInterval
    ) {
        self.preparationDuration = preparationDuration
        self.creationDuration = creationDuration
        self.lifecycleDuration = lifecycleDuration
        self.totalDuration = totalDuration
    }

    /// 异步准备及取消检查。
    public let preparationDuration: TimeInterval
    /// 将实例标记为就绪并调用 moduleDidCreate。
    public let creationDuration: TimeInterval
    /// 同步当前窗口快照、分发创建事件及相关框架开销。
    public let lifecycleDuration: TimeInterval
    public let totalDuration: TimeInterval
}

extension ModoraManager {
    /// 仅记录成功创建的实例，失败后由模块参与者恢复上次成功的指标。
    public internal(set) var startupDurations: [ModuleDescriptor.ID: TimeInterval] {
        get {
            moduleEngine.durations
        }
        _modify {
            yield &moduleEngine.durations
        }
    }
    public internal(set) var startupMetrics: [ModuleDescriptor.ID: ModuleStartupMetrics] {
        get {
            moduleEngine.metrics
        }
        _modify {
            yield &moduleEngine.metrics
        }
    }
}
