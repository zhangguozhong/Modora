import Foundation

/// 回调可同步重入，也可创建继承任务局部值的子任务。只记录窗口身份与代次，不延长管理器生命周期。
package struct SceneOrigin: Sendable {
    @TaskLocal
    package static var current: SceneOrigin?
    /// 审核回调及其普通子任务只允许返回决策，不能绕过策略向另一个窗口提交操作。
    @TaskLocal
    package static var reviewing = false
    package let owner: ObjectIdentifier
    package let generation: UUID?
    package init(_ manager: ModoraManager, generation: UUID?) {
        owner = ObjectIdentifier(manager)
        self.generation = generation
    }
}

extension ModoraManager {
    /// 失效回调仍须完成清理，但不得向下一窗口写入请求。
    package var acceptsInput: Bool {
        guard
            PageActivation.epoch == nil
                || (PageActivation.epoch == pageTaskEpoch && pendingNative == nil
                    && !Task.isCancelled)
        else {
            rejectedPageInputCount &+= 1
            return false
        }
        guard !SceneOrigin.reviewing, EventExecution.current?.valid != false,
            OperationOrigin.current?.revoked != true
        else {
            return false
        }
        guard let origin = SceneOrigin.current, origin.owner == ObjectIdentifier(self) else {
            return true
        }
        return origin.generation == contextGeneration
    }

    /// 常见路径整批复用一个来源。只有同一批中发生代次变化或进入断开清理才切换。
    func commandGeneration(_ command: OperationCommand) -> UUID? {
        // reset 命令本身已经位于新代次。清理必须在无写权限的上下文运行，
        // 包括事件池延迟到旧处理者结束后才执行的销毁回调。
        if case .reset = command {
            return nil
        }
        if case .lifecycle(let change, let epoch) = command {
            switch change {
            case .phase(.unattached): return nil
            case .phase, .connect: return epoch
            default: break
            }
        }
        return contextGeneration
    }
}
