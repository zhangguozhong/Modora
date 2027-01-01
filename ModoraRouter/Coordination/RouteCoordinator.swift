import ModoraCore
import ModoraPresentation
import Foundation

/// 只有独立请求需要等待返回值。页面展示和只读查询不进入这条执行路径。
enum RouteOperation {
    case resolve, perform
}

/// 单次请求的值类型执行器。只在请求存活期间引用所属窗口，不缓存到管理器中。
/// 取消与上下文代次分别校验，避免排队期间重置导致旧请求在新窗口构建。
@MainActor
struct RouteCoordinator {
    let manager: ModoraManager
    var captureLease: ((ScopeLease) -> Void)? = nil
    /// 复用窗口的串行命令队列。reset 不丢弃带 continuation 的命令，过期请求也必须恢复调用方。
    func requestResult<T>(
        _ route: any ModuleRoute,
        as type: T.Type,
        source: ModuleRouter?,
        operation: RouteOperation
    ) async throws -> T {
        try Task.checkCancellation()
        guard manager.acceptsInput else {
            throw ModoraError.injectionEnded
        }
        let endWait = try ServiceResolution.beginWait(for: manager, type: Swift.type(of: route))
        defer {
            endWait?()
        }
        let epoch = manager.contextGeneration
        // 不让 UnsafeCurrentTask 逃离其借用范围。取消从任意线程写入，窗口在执行前与提交前检查。
        let cancellation = OperationCancellation()
        let unsubscribe = cancellation.observeQueue(in: manager)
        defer {
            unsubscribe?()
        }
        return try await withTaskCancellationHandler(
            operation: {
                try await self.submitResult(
                    route,
                    as: type,
                    source: source,
                    operation: operation,
                    epoch: epoch,
                    cancellation: cancellation
                )
            },
            onCancel: {
                cancellation.cancel()
            }
        )
    }

    private func submitResult<T>(
        _ route: any ModuleRoute,
        as type: T.Type,
        source: ModuleRouter?,
        operation: RouteOperation,
        epoch: UUID,
        cancellation: OperationCancellation
    ) async throws -> T {
        let sourceOrigin = OperationOrigin.current
        let caller = EventExecution.current
        return try await withMainActorResult { continuation in
            // 排队期间取消直接唤醒调用方。开始执行后只由事务结束路径恢复 continuation。
            cancellation.onQueuedCancel = { error in
                continuation.resume(throwing: error)
            }
            let run: @MainActor () async -> Void = {
                guard cancellation.begin() else {
                    return
                }
                do {
                    let validate = {
                        if cancellation.isCancelled {
                            throw CancellationError()
                        }
                        guard sourceOrigin?.revoked != true, caller?.valid != false,
                            self.manager.contextGeneration == epoch,
                            !self.manager.isDisconnected,
                            source.map({
                                self.manager.acceptsRouter($0.token, generation: $0.generation)
                            }) ?? true
                        else {
                            throw ModoraError.injectionEnded
                        }
                    }
                    try validate()
                    let value = try await self.buildResult(
                        route,
                        as: type,
                        operation: operation,
                        cancellation: cancellation,
                        sourceOrigin: sourceOrigin,
                        validate: validate
                    )
                    continuation.resume(returning: MainActorResult(value))
                } catch {
                    self.manager.scheduler.recordFailure(error)
                    continuation.resume(throwing: error)
                }
            }
            manager.scheduler.submit(
                operation == .perform ? .performAction(run) : .resolveRoute(run),
                to: manager,
                cancellation: cancellation,
                target: (route, source)
            )
        }
    }

    /// 对操作的直接依赖去重。预取的第一个临时工厂值只交付一次，后续请求仍按原作用域解析。
    private func prepareAction(
        _ destination: ModuleDestination,
        services: InjectionContext,
        scope: ResourceScope,
        transaction: OperationTransaction
    ) async throws {
        guard let lookup = services.lookup else {
            throw ModoraError.injectionEnded
        }
        var values: [ObjectIdentifier: Any] = [:]
        for type in destination.actionServices where type != ModuleRouter.self {
            let key = ObjectIdentifier(type)
            if values[key] == nil {
                values[key] = try lookup(type)
                try transaction.validate(in: manager)
            }
        }
        services.preparedValues = values
        scope.providers.formUnion(services.dependencies)
        try await transaction.prepare(in: manager)
    }

    private func buildResult<T>(
        _ route: any ModuleRoute,
        as type: T.Type,
        operation: RouteOperation,
        cancellation: OperationCancellation,
        sourceOrigin: OperationOrigin?,
        validate: @escaping () throws -> Void
    ) async throws -> T {
        let request = Swift.type(of: route)
        let descriptor = try manager.catalog.routes.lookup(request).get()
        let item = descriptor.registration
        let destination = descriptor.destination
        let action = operation == .perform
        // 保留旧 Any 擦除入口，实际返回值仍在执行后核对，绝不重试操作体。
        guard destination.supports(action ? .perform : .resolve),
            !action || destination.outputType == Void.self || destination.outputType == Any.self
        else {
            throw ModoraError.invalidDestination(module: item.type, route: request)
        }
        let transaction = OperationTransaction(item: item, intent: .start, manager: manager)
        manager.beginTransaction(
            transaction,
            category: .router,
            operation: action ? .perform : .resolve,
            route: request,
            source: sourceOrigin
        )
        transaction.permitted = {
            (try? validate()) != nil
        }
        cancellation.attach(transaction)
        defer {
            manager.finishTransaction(transaction)
        }
        return try await OperationOrigin.$current.withValue(transaction.origin) {
            // 拦截器本身也可以请求卸载，调用业务代码前先登记真实来源。
            if let source = descriptor.source {
                transaction.touch(source)
            }
            do {
                try transaction.checkBudget()
                if let allow = manager.shouldOpenModule {
                    guard allow(item) else {
                        throw ModoraError.navigationRejected(module: item.type, route: request)
                    }
                    try transaction.validate(in: manager)
                }
                guard manager.shouldOpenRoute?(route) != false
                else {
                    throw ModoraError.navigationRejected(module: item.type, route: request)
                }
                // 保留串行调度、拦截、取消与单次执行语义。无依赖操作无需分配页面、UUID、路由器和注入上下文。
                if action, !descriptor.requiresInstance, let invoke = destination.directAction {
                    try transaction.validate(in: manager)
                    try validate()
                    let raw: Any
                    do {
                        raw = try invoke(route)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let error as ModoraError {
                        throw error
                    } catch {
                        throw ModoraError.routeFailed(route: request, underlying: error)
                    }
                    try validate()
                    try transaction.validate(in: manager)
                    guard let result = raw as? T else {
                        throw ModoraError.invalidDestination(module: item.type, route: request)
                    }
                    try transaction.checkBudget()
                    transaction.commit(in: manager)
                    return result
                }
                let scope = ResourceScope(owner: item)
                transaction.candidatePage = scope
                let id = UUID()
                let router = ModuleRouter(
                    manager: manager,
                    token: id,
                    generation: transaction.generation
                )
                if let source = descriptor.source {
                    scope.providers.insert(source)
                }
                try transaction.validate(in: manager)
                // 路由组的描述仅用于索引、历史和卸载，独立执行无需创建 ApplicationModule。
                let module =
                    descriptor.requiresInstance
                    ? try manager.requireModules().buildInitializationPlan(
                        for: item,
                        transaction: transaction
                    ) : nil
                if !action && descriptor.requiresInstance {
                    try await transaction.prepare(in: manager)
                }
                try validate()
                try transaction.validate(in: manager)
                let services = ServiceResolver.makeContext(
                    in: manager,
                    for: item,
                    transaction: transaction,
                    page: scope
                )
                let lease = action ? nil : ScopeLease(id: id)
                scope.lease = lease
                services.router = router
                // SwiftUI 的值类型可能拷贝，注入包装器随副本共享同一个租约。
                services.lease = lease
                let raw: Any
                do {
                    defer {
                        scope.cleanup = services.cleanup
                        if scope.providers.isEmpty {
                            scope.providers = services.dependencies
                        } else {
                            scope.providers.formUnion(services.dependencies)
                        }
                        services.close()
                    }
                    if action {
                        // 只收集依赖，绝不为探测服务而试跑业务方法。准备失败或取消不会进入操作体。
                        try await prepareAction(
                            destination,
                            services: services,
                            scope: scope,
                            transaction: transaction
                        )
                        try validate()
                        try transaction.validate(in: manager)
                        services.executingAction = true
                    }
                    @MainActor
                    func render() throws -> Any {
                        try manager.withModuleCallback(item.id) {
                            try RouteBuilder.render(
                                destination,
                                module: module,
                                route: route,
                                router: router
                            ) {
                                services
                            }
                        }
                    }
                    // 操作可能已经提交外部写入，不能像页面一样在闭包返回后补抛字段绑定错误。
                    // 与 directAction 一致，操作内临时创建的对象遵循普通对象的解析规则。
                    // 显式依赖由 prepareAction 提前准备，context.resolve 仍复用本次事务。
                    if action {
                        raw = try render()
                    } else {
                        raw = try services.checkedBuild(render)
                    }
                    if !services.sharedRoots.isEmpty, let object = raw as? any RouteScopeObject,
                        services.sharedRoots.contains(ObjectIdentifier(object))
                    {
                        throw ModoraError.lifetimeMismatch(
                            module: item.type,
                            service: Swift.type(of: object)
                        )
                    }
                    try transaction.validate(in: manager)
                    if !action { try services.finishConstruction(raw) }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as ModoraError {
                    throw error
                } catch {
                    throw ModoraError.routeFailed(route: request, underlying: error)
                }
                guard raw is T else {
                    throw ModoraError.invalidDestination(module: item.type, route: request)
                }
                // 已就绪的依赖无须进入异步准备阶段。绑定回调可能重入，保留提交前校验。
                if transaction.hasPendingInstances {
                    try await transaction.prepare(in: manager)
                }
                try validate()
                try transaction.validate(in: manager)
                let output =
                    try lease.map {
                        try manager.retainResult(
                            raw,
                            lease: $0,
                            router: router,
                            deferred: services.hasDeferredBinding,
                            scope: scope
                        )
                    }
                    ?? raw
                guard let value = output as? T else {
                    throw ModoraError.invalidDestination(module: item.type, route: request)
                }
                try validate()
                try transaction.validate(in: manager)
                try transaction.checkBudget()
                manager.dependencies.recordPersistent(services.persistentProviders, for: item)
                transaction.commit(in: manager)
                transaction.candidatePage = nil
                if action {
                    scope.release()

                } else {
                    manager.resourceScopes.insert(scope, id: id)
                    lease?.commit(to: manager.releaseCoordinator)
                    if let lease {
                        captureLease?(lease)
                    }
                }
                return value
            } catch {
                transaction.rollback(in: manager, error: error)
                if cancellation.isCancelled {
                    throw CancellationError()
                }
                throw error
            }
        }
    }
}
