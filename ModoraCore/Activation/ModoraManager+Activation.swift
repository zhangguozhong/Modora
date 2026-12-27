import Foundation

extension ModoraManager {
    /// 管理器负责连接业务协议和长期状态。一次事务独占准备、提交或回滚，禁止异步并行发布。
    func activate(
        _ item: ModuleDescriptor,
        intent: ActivationIntent,
        destination: ModuleDestination? = nil
    ) async {
        guard !disabledModuleIDs.contains(item.id) else {
            reportError(.moduleDisabled(item.type))
            return
        }
        let transaction = ModuleActivationTransaction(item: item, intent: intent, manager: self)
        currentActivation = transaction
        defer {
            currentActivation = nil
        }
        do {
            if case .present(let route, _) = intent {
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
            let module = try buildInitializationPlan(for: item, transaction: transaction)
            // 独立路由组没有业务 prepare，和页面新增的依赖合并成一批；子应用仍须先完成自身准备。
            if item.routeProvider == nil, !transaction.pendingInstances.isEmpty {
                try await transaction.prepare(in: self)
            }
            try transaction.validate(in: self)
            switch intent {
            case .present(let route, let navigation):
                try await render(
                    item,
                    module: module,
                    destination: destination,
                    route: route,
                    navigation: navigation,
                    transaction: transaction
                )
            case .start, .prewarm:
                applicationContext.serviceStore.commit(serviceContainer.application.values)
                storage.pinned.insert(item.id)
                lastError = nil
            case .handleEvent:
                applicationContext.serviceStore.commit(serviceContainer.application.values)
                lastError = nil
            }
        } catch {
            transaction.rollback(in: self)
            if transaction.isCurrent(in: self) {
                reportError(
                    error as? ModoraError
                        ?? .initializationFailed(module: item.type, underlying: error)
                )
            }
        }
    }
}
