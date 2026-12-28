import ModoraCore

/// 通过现有 initializationFailed 的 underlying 暴露具体原因，不扩充旧错误枚举。
public enum ModuleWorkError: Error {
    case timedOut, busy
}

/// 业务完成、截止和外部取消在主执行器上竞争同一个恢复权。
/// 不能使用任务组等待所有子任务，否则不响应取消的 SDK 仍会阻塞整个窗口。
@MainActor
private final class ModuleWork {
    private var continuation: CheckedContinuation<Void, Error>?
    private var job: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private(set) var draining: Task<Void, Never>?
    let source: OperationOrigin
    init(_ source: OperationOrigin) {
        self.source = source
    }

    func finish(_ result: Result<Void, Error>, interrupt: Bool = false) {
        guard let pending = continuation else {
            return
        }
        // cancel 可能同步调用业务的取消处理器，先取走续体并撤销凭据，避免重入。
        continuation = nil
        timer?.cancel()
        timer = nil
        if interrupt {
            source.revoke()
            draining = job
            OperationOrigin.$current.withValue(source) {
                job?.cancel()
            }
        }
        job = nil
        pending.resume(with: result)
    }

    func run(
        context: ServiceResolution,
        deadline: OperationDeadline?,
        body: @escaping @MainActor () async throws -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { pending in
            continuation = pending
            job = Task { @MainActor [weak self, source] in
                do {
                    try Task.checkCancellation()
                    guard deadline?.remaining != 0 else {
                        throw ModuleWorkError.timedOut
                    }
                    try await ServiceResolution.$current.withValue(context) {
                        try await OperationOrigin.$current.withValue(source) {
                            try await body()
                        }
                    }
                    self?.finish(.success(()))
                } catch {
                    source.revoke()
                    self?.finish(.failure(error))
                }
            }
            if let deadline {
                timer = Task { @MainActor [weak self] in
                    while true {
                        let remaining = deadline.remaining
                        guard remaining > 0 else {
                            break
                        }
                        do {
                            try await Task.sleep(nanoseconds: UInt64(remaining * 1e9))
                        } catch {
                            return
                        }
                    }
                    self?.finish(.failure(ModuleWorkError.timedOut), interrupt: true)
                }
            }
        }
    }
}

extension ModoraManager {
    /// prepare 与进入校验共享取消边界。正常完成后派生任务仍受实例和会话约束。
    /// 提前退出时只把当前实例与候选页交给清理池，业务任务无需持有事务和窗口。
    func runModuleWork(
        _ instance: any ApplicationModule,
        item: ModuleDescriptor,
        transaction: OperationTransaction,
        deadline: OperationDeadline?,
        body: @escaping @MainActor () async throws -> Void
    ) async throws {
        try transaction.validate(in: self)
        let deadline = OperationDeadline.earliest(deadline, transaction.deadline)
        guard deadline?.remaining != 0 else {
            transaction.cancellationReason = .timeout
            throw ModuleWorkError.timedOut
        }
        guard !events.pool.isDraining(instance),
            events.pool.admits(item.id, limits: configuration.taskLimits)
        else {
            transaction.cancellationReason = .capacity
            throw ModuleWorkError.busy
        }
        let source = OperationOrigin(
            self,
            instance: instanceOrigins[item.id],
            transaction: transaction.origin
        )
        if let deadline {
            source.expired = {
                deadline.remaining == 0
            }
        }
        let context = ServiceResolution(self)
        let work = ModuleWork(source)
        transaction.interrupt = { [weak work] in
            work?.finish(.failure(CancellationError()), interrupt: true)
        }
        defer {
            transaction.interrupt = nil
            context.finish()
            if let task = work.draining {
                let page = transaction.candidatePage
                transaction.candidatePage = nil
                events.pool.drain(task, instance: instance, owner: item.id, page: page)
            }
        }
        do {
            try await work.run(context: context, deadline: deadline, body: body)
            try transaction.validate(in: self)
            guard deadline?.remaining != 0 else {
                throw ModuleWorkError.timedOut
            }
            source.expired = nil
        } catch {
            source.revoke()
            if deadline?.remaining == 0 {
                transaction.cancellationReason = .timeout
                throw ModuleWorkError.timedOut
            }
            throw error
        }
    }
}
