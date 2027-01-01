import ModoraCore
import Foundation

/// 可选的子应用进入校验。首次展示、跨子应用打开和返回都会在页面及依赖准备完成后调用。
/// 校验通过才发送正式进入和退出通知。拒绝时抛错，不应抢占播放器、摄像头等独占资源。
/// 使用已注入的依赖，避免向当前窗口提交需要等待结果的请求。长任务需要响应取消。
@MainActor
public protocol SubApplicationEntryValidating: AnyObject {
    func validateEntry() async throws
}

/// 细分进入失败的原因，避免给已有 ModoraError 穷举匹配引入新分支。
public enum EntryValidationFailure {
    /// 已超出窗口配置的进入预算。
    case timedOut
    /// 校验器主动抛出 CancellationError。宿主注销或断窗不会向新会话报告旧错误。
    case cancelled
    /// 同一缓存实例仍有一次已取消的校验尚未返回。
    case busy
    /// 保留原始业务错误，不自动输出可能包含敏感信息的描述。
    case rejected(underlying: any Error)
}

extension ModoraManager {
    /// 按窗口设置。回滚完成后先通知诊断观察者，再走原有错误通道。闭包引用宿主时请弱捕获。
    public var onEntryValidationFailure:
        (@MainActor (ModuleDescriptor, EntryValidationFailure) -> Void)?
    {
        get {
            moduleWindowState.validationFailure
        }
        set {
            moduleWindowState.validationFailure = newValue
        }
    }

    /// 校验按窗口和事务隔离。无校验协议的旧子应用直接返回，不创建任务或定时器。
    package func requiresEntryCheck(_ item: ModuleDescriptor) -> Bool {
        item.type is any SubApplicationEntryValidating.Type
    }
    package func validateEntry(
        _ app: any ApplicationEntry,
        item: ModuleDescriptor,
        route: (any ModuleRoute)?,
        transaction: OperationTransaction
    ) async throws {
        guard let validator = app as? any SubApplicationEntryValidating else {
            return
        }
        try transaction.beginValidation()
        let deadline = configuration.timeout.entryValidation.map(OperationDeadline.init)
        do {
            try await runModuleWork(app, item: item, transaction: transaction, deadline: deadline) {
                try await validator.validateEntry()
            }
        } catch {
            try transaction.validate(in: self)
            let reason: EntryValidationFailure
            switch error {
            case ModuleWorkError.timedOut: reason = .timedOut
            case ModuleWorkError.busy: reason = .busy
            case is CancellationError: reason = .cancelled
            default: reason = .rejected(underlying: error)
            }
            transaction.reportValidationFailure = { [weak self] in
                self?.onEntryValidationFailure?(item, reason)
            }
            throw (error as? ModoraError)
                ?? ModoraError.navigationRejected(
                    module: item.type,
                    route: route.map {
                        Swift.type(of: $0)
                    }
                )
        }
    }
}
