import Foundation

/// 诊断仅携带随机分组 ID、固定分类、人数及单调时钟耗时。不会将业务条件名、参数或错误文本送到日志。
public struct RequirementEvent: Sendable {
    public enum State: Sendable, Equatable {
        /// 首位等待者创建处理任务，或新成员加入正在处理的组。
        case started, joined
        /// 单项退出时其余成员继续等待。最后一项退出时发送 cancelled。
        case left, cancelled
        /// 处理结束。completed 仅表示可以复审，不能据此判定页面已经展示。
        case completed, denied, failed
    }
    public let id: UUID
    public let state: State
    public let count: Int
    public let duration: TimeInterval
    public let failure: RouteReviewFailure?
}
