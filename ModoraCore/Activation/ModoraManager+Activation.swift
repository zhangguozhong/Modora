import Foundation

extension ModoraManager {
    /// 管理器负责连接业务协议和长期状态。一次事务独占准备、提交或回滚，禁止异步并行发布。
    func activate(_ item: ModuleDescriptor, intent: ActivationIntent) async {
        guard !disabledModuleIDs.contains(item.id) else {
            reportError(.moduleDisabled(item.type))
            return
        }
        let transaction = ModuleActivationTransaction(item: item, intent: intent, manager: self)
        activation = transaction
        defer {
            activation = nil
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
            try await transaction.prepare(in: self)
            try transaction.validate(in: self)
            switch intent {
            case .present(let route, let navigation):
                try render(
                    item,
                    module: module,
                    route: route,
                    navigation: navigation,
                    transaction: transaction
                )
            case .start, .prewarm:
                applicationContext.serviceStore.commit(serviceContainer.application.values)
                pinnedModuleIDs.insert(item.id)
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
