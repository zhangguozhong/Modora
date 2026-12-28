import Foundation

/// 提交时用单调时钟确定截止点。即使主执行器繁忙，定时任务也不会重新获得整段预算。
package struct OperationDeadline: Sendable {
    /// 每个阶段可以缩短预算，不允许重置已经消耗的事务时间。
    package static func earliest(_ a: Self?, _ b: Self?) -> Self? {
        guard let a, let b else {
            return a ?? b
        }
        return a.end < b.end ? a : b
    }
    let end: TimeInterval
    package init(_ seconds: TimeInterval) {
        let limit = Double(UInt64.max / 2) / 1e9
        end =
            Double(DispatchTime.now().uptimeNanoseconds) / 1e9
            + (seconds.isFinite ? min(max(0, seconds), limit) : 0)
    }
    package var remaining: TimeInterval {
        max(0, end - Double(DispatchTime.now().uptimeNanoseconds) / 1e9)
    }
}
