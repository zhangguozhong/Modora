import Foundation

extension ModoraManager {
    /// 递归注入时每一层使用自身的实例身份，事务根始终相同。
    /// 这样销毁消费者不会同时撤销仍被其他模块使用的提供者。
    package func callbackOrigin(_ id: ModuleDescriptor.ID) -> OperationOrigin? {
        guard let instance = instanceOrigins[id] else {
            return OperationOrigin.source(in: self)
        }
        return OperationOrigin(self, instance: instance, transaction: currentOperation?.origin)
    }

    /// 普通 Task 继承回调凭据。同步调用结束不等于任务结束，凭据仅在实例退出时撤销。
    package func withModuleCallback<Result>(
        _ id: ModuleDescriptor.ID,
        _ body: () throws -> Result
    ) rethrows -> Result {
        try OperationOrigin.$current.withValue(callbackOrigin(id), operation: body)
    }

    /// 先撤销再删除。即便新的同类型实例立即创建，旧任务也不会重新取得权限。
    package func retireOrigin(_ id: ModuleDescriptor.ID) {
        instanceOrigins.removeValue(forKey: id)?.retired = true
    }
}
