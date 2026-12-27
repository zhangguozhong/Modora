import Foundation

/// 提交时用单调时钟确定截止点。即使主执行器繁忙，定时任务也不会重新获得整段预算。
struct OperationDeadline {
    let end: TimeInterval
    init(_ seconds: TimeInterval) {
        let limit = Double(UInt64.max / 2) / 1e9
        end =
            Double(DispatchTime.now().uptimeNanoseconds) / 1e9
            + (seconds.isFinite ? min(max(0, seconds), limit) : 0)
    }
    var remaining: TimeInterval {
        max(0, end - Double(DispatchTime.now().uptimeNanoseconds) / 1e9)
    }
}
