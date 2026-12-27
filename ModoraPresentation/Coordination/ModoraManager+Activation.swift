import ModoraCore
import Foundation

extension ModoraManager {
    /// 管理器负责连接业务协议和长期状态。一次事务独占准备、提交或回滚，禁止异步并行发布。
    package func activate(
        _ item: ModuleDescriptor,
        intent: ActivationIntent,
        destination: ModuleDestination? = nil
    ) async {
        guard !disabledModuleIDs.contains(item.id) else {
            reportError(.moduleDisabled(item.type))
            return
        }
        let transaction = OperationTransaction(item: item, intent: intent, manager: self)
        currentOperation = transaction
        defer {
            currentOperation = nil
        }
        await OperationOrigin.$current.withValue(transaction.origin) {
            do {
                if case .present(let route, _) = intent {
                    if let route,
                        let source = catalog.routes.source(
                            for: ObjectIdentifier(Swift.type(of: route))
                        )
                    {
                        transaction.touch(source)
                    }
                    guard shouldOpenModule?(item) != false else {
                        throw ModoraError.navigationRejected(module: item.type, route: nil)
                    }
                    try transaction.validate(in: self)
                    if let route, shouldOpenRoute?(route) == false {
                        throw ModoraError.navigationRejected(
                            module: item.type,
                            route: Swift.type(of: route)
                        )
                    }
                }
                try transaction.validate(in: self)
                // 路由组的描述仅用于索引、历史和卸载，独立执行无需创建 ApplicationModule。
                let module =
                    item.routeSource == nil
                    ? try requireModules().buildInitializationPlan(
                        for: item,
                        transaction: transaction
                    ) : nil
                // 独立路由组没有业务 prepare，和页面新增的依赖合并成一批；子应用仍须先完成自身准备。
                if item.routeSource == nil, transaction.hasPendingInstances {
                    try await transaction.prepare(in: self)
                }
                try transaction.validate(in: self)
                switch intent {
                case .present(let route, let navigation):
                    // 第一批已按依赖顺序完成创建。页面新增依赖仍由同一事务准备，
                    // 后续失败会逆序补偿本次创建的模块。
                    try await render(
                        item,
                        module: module,
                        destination: destination,
                        route: route,
                        navigation: navigation,
                        transaction: transaction
                    )
                case .start, .prewarm:
                    transaction.commit(in: self)
                    storage.pinned.insert(item.id)
                    lastError = nil
                case .handleEvent:
                    transaction.commit(in: self)
                    lastError = nil
                }
            } catch {
                transaction.rollback(in: self)
                if transaction.isCurrent(in: self) {
                    // 宿主错误恢复属于新的输入，不能继承已回滚的操作权限。
                    // 仅解除操作来源，仍保留窗口代次和事件权限。
                    OperationOrigin.$current.withValue(nil) {
                        reportError(
                            error as? ModoraError
                                ?? .initializationFailed(module: item.type, underlying: error)
                        )
                    }
                }
            }
        }
    }
}
