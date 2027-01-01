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
        switch intent {
        case .present(let route, _):
            beginTransaction(
                transaction,
                category: route == nil ? .module : .router,
                operation: .open,
                route: route.map {
                    Swift.type(of: $0)
                }
            )
        case .handleEvent: beginTransaction(transaction, category: .event, operation: .prepare)
        case .start: beginTransaction(transaction, category: .module, operation: .start)
        case .prewarm: beginTransaction(transaction, category: .module, operation: .prewarm)
        }
        defer {
            finishTransaction(transaction)
        }
        await OperationOrigin.$current.withValue(transaction.origin) {
            do {
                try transaction.checkBudget()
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
                if case .present(_, .pop) = intent, let backRequest = scheduler.running,
                    let id = backRequest.destinationID,
                    history.entries.contains(where: { $0.token == id && $0.live != nil })
                {
                    try validateDeparture()
                    guard let view = history.entries.first(where: { $0.token == id })?.live?.view
                    else { throw RequestFailure.replaced }
                    // 复用页面不等于复用旧权限。等待校验后重新检查事务与返回来源，
                    // 拒绝时尚未改写宿主，也不消费历史，因此可以在权限恢复后重试。
                    if view.id != activeModuleID && item.isSubApp {
                        guard let app = instances[item.id] as? any ApplicationEntry else {
                            throw RequestFailure.replaced
                        }
                        try await requireModules().validateEntry(
                            app,
                            item: item,
                            route: view.route,
                            transaction: transaction
                        )
                        try transaction.validate(in: self)
                        try validateDeparture()
                    }
                    if navigator is HostCheckpoint {
                        let before = history.entries.prefix { $0.token != id }
                        let ids = before.compactMap { $0.live?.view.token } + [id]
                        try await awaitHost(
                            view.page as Any,
                            transaction,
                            path: ids,
                            policy: view.navigationPolicy
                        )
                    }
                    defer { settlePresentation(transaction) }
                    try restoreRetainedPage(id, backRequest, transaction)
                    return
                }
                // 路由组的描述仅用于索引、历史和卸载，独立执行无需创建 ApplicationModule。
                let module =
                    item.routeSource == nil
                    ? try requireModules().resolveModuleInstance(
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
                    try transaction.checkBudget()
                    transaction.commit(in: self)
                    storage.pinned.insert(item.id)
                    lastError = nil
                case .handleEvent:
                    try transaction.checkBudget()
                    transaction.commit(in: self)
                    lastError = nil
                }
            } catch {
                transaction.rollback(in: self, error: error)
                if transaction.isCurrent(in: self) {
                    // 宿主错误恢复属于新的输入，不能继承已回滚的操作权限。
                    // 仅解除操作来源，仍保留窗口代次和事件权限。
                    OperationOrigin.$current.withValue(nil) {
                        // 补偿全部完成后再交付业务错误，允许宿主发起独立恢复操作。
                        transaction.reportValidationFailure?()
                        guard transaction.isCurrent(in: self) else {
                            return
                        }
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
