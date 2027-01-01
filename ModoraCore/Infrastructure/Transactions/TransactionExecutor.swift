import Foundation

/// 整体操作预算耗尽。模块阶段还会保留相应的模块错误及底层原因。
public enum OperationFailure: Error {
    case timedOut
}

extension OperationTransaction {
    /// 事务拥有来源的轻量凭据，提交后立即解绑。目标页面已交付的副作用不随来源回滚。
    func detachSource() {
        upstream?.observe(operationID, nil)
        upstream = nil
        origin.upstream = nil
    }
}

extension ModoraManager {
    /// 四条执行路径共用相同的入口和终态检查。业务参与者只处理自己的缓存和依赖补偿。
    package func beginTransaction(
        _ transaction: OperationTransaction,
        category: DiagnosticEvent.Category,
        operation: DiagnosticEvent.Operation,
        route: Any.Type? = nil,
        source: OperationOrigin? = nil
    ) {
        currentOperation = transaction
        scheduler.running?.transaction = transaction
        if onRequestEvent != nil || testSink != nil {
            transaction.timings = scheduler.running?.timings
        }
        transaction.category = category
        transaction.operationName = operation
        transaction.routeType = route
        if let parent = source ?? commandSource, parent.manager !== self {
            transaction.upstream = parent
            transaction.origin.upstream = parent
            parent.observe(transaction.operationID) { [weak transaction] in
                guard let transaction else {
                    return
                }
                transaction.cancellationReason = .sourceRevoked
                transaction.cancel()
            }
        }
    }

    /// 调用方在 defer 中结束事务。异常提前退出也必须补偿，先清除当前操作再允许观察者重入。
    package func finishTransaction(_ transaction: OperationTransaction) {
        guard currentOperation === transaction else {
            return
        }
        if transaction.phase.canFinish {
            transaction.rollback(in: self, error: CancellationError())
        }
        if let error = transaction.failure, scheduler.running?.failure == nil {
            scheduler.running?.failure = error
        }
        if let timing = transaction.timings { scheduler.running?.timings = timing }
        currentOperation = nil
        guard !deliveringDiagnostic,
            transaction.generation == contextGeneration
        else {
            return
        }
        testSink?.record(transaction.failedPhase ?? transaction.phase)
        guard let handler = onDiagnosticEvent else { return }
        deliveringDiagnostic = true
        defer {
            deliveringDiagnostic = false
        }
        let event = DiagnosticEvent(
            operationID: transaction.operationID,
            category: transaction.category,
            operation: transaction.operationName,
            phase: transaction.failedPhase ?? transaction.phase,
            module: modulesByID[transaction.activatingModuleID]?.name,
            route: transaction.routeType.map {
                String(reflecting: $0)
            },
            duration: ProcessInfo.processInfo.systemUptime - transaction.started,
            error: transaction.failure,
            cancellationReason: transaction.cancellationReason
        )
        handler(event)
    }
}
