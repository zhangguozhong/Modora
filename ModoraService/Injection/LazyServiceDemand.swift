import ModoraCore
import Foundation

/// 同一属性的并发访问共享构造，但每位调用者有自己的取消许可。不能把首个事件的
/// 生命周期当作整次加载的寿命。取消标记可跨线程设置，提交前在主执行器上再次核实。
@MainActor
final class LazyServiceDemand {
    init() {}
    /// 首个有效等待者所属的页面激活期。不同周期不能合并需求。
    var activation: UUID?
    let cancellation = OperationCancellation()
    weak var recipient: AnyObject?
    weak var transaction: OperationTransaction?
    struct Waiter {
        init(cancellation: OperationCancellation, origin: OperationOrigin?) {
            self.cancellation = cancellation
            self.origin = origin
        }

        let cancellation: OperationCancellation
        let origin: OperationOrigin?
    }
    var waiters: [UUID: Waiter] = [:]
    var active: Bool {
        waiters.values.contains {
            !$0.cancellation.isCancelled && $0.origin?.revoked != true
        }
    }
    func remove(_ id: UUID) {
        waiters[id] = nil
        if !active {
            cancellation.cancel()
            transaction?.cancel()
        }
    }
}
