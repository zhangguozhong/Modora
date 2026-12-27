import ModoraCore
import Foundation

/// 可选的子应用进入校验。首次展示、跨子应用打开和返回都会在页面及依赖准备完成后调用。
/// 校验通过才发送正式进入和退出通知。拒绝时抛错，不应抢占播放器、摄像头等独占资源。
/// 使用已注入的依赖，避免向当前窗口提交需要等待结果的请求。长任务需要响应取消。
@MainActor
public protocol SubApplicationEntryValidating: AnyObject {
    func validateEntry() async throws
}

extension ModoraManager {
    /// 校验按窗口和事务隔离。无校验协议的旧子应用直接返回，不创建任务或定时器。
    package func validateEntry(
        _ app: any ApplicationEntry,
        item: ModuleDescriptor,
        route: (any ModuleRoute)?,
        transaction: OperationTransaction
    ) async throws {
        guard let validator = app as? any SubApplicationEntryValidating else {
            return
        }
        let deadline = configuration.entryValidationTimeout.map(OperationDeadline.init)
        let rejection = ModoraError.navigationRejected(
            module: item.type,
            route: route.map {
                Swift.type(of: $0)
            }
        )
        guard deadline?.remaining != 0 else {
            throw rejection
        }
        let source = callbackOrigin(item.id)
        let context = ServiceResolution(self)
        defer {
            context.finish()
        }
        // 单独持有可取消的任务，不能取消负责消费整个窗口命令队列的任务。
        // 子任务继承实例和事务凭据，失败时其派生的命令也会因事务回滚而失效。
        let task = Task { @MainActor in
            try Task.checkCancellation()
            guard deadline?.remaining != 0 else {
                throw rejection
            }
            try await ServiceResolution.$current.withValue(context) {
                try await OperationOrigin.$current.withValue(source) {
                    try await validator.validateEntry()
                }
            }
        }
        transaction.entryValidationTask = task
        let timer = deadline.map { limit in
            Task { @MainActor in
                while limit.remaining > 0 {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(limit.remaining * 1e9))
                    } catch {
                        return
                    }
                }
                task.cancel()
            }
        }
        defer {
            timer?.cancel()
            transaction.entryValidationTask = nil
        }
        // 等业务退出后再释放它仍可能使用的依赖。即使业务吞掉取消，迟到的成功也不能提交。
        let result = await task.result
        try transaction.validate(in: self)
        guard deadline?.remaining != 0 else {
            throw rejection
        }
        if case .failure(let error) = result {
            throw (error as? ModoraError) ?? rejection
        }
    }
}
