import ModoraCore

extension ModoraManager {
    /// 安装普通对象可见的应用服务来源。管理器由宿主持有，框架不延长其寿命。
    /// 仅公开独立的 application 工厂。不会根据前台状态选取窗口或登录账号。
    /// 重复安装同一个管理器是幂等的，切换应用根前需由原宿主显式移除。
    public func installApplicationServices() throws {
        try Task.checkCancellation()
        try validateServiceGraph()
        guard acceptsInput, !isDisconnected,
            ServiceAccessContext.application?.manager == nil
                || ServiceAccessContext.application?.manager === self
        else { throw ModoraError.injectionEnded }
        if ServiceAccessContext.application?.manager === self { return }
        ServiceAccessContext.application = ServiceAccessContext(self, access: .application)
    }

    /// 只撤销本管理器签发的读取权限。旧属性不会自动跟随新安装的应用根。
    public func removeApplicationServices() {
        // 失败事务、旧会话和已卸载模块派生的任务不能撤销后来安装的根。
        // 不检查当前窗口的连接状态，保留宿主在断开后主动清理的能力。
        guard acceptsInput, !Task.isCancelled, ServiceAccessContext.application?.manager === self
        else {
            return
        }
        ServiceAccessContext.application = nil
    }

    /// 宿主在真实窗口的同步事件或根视图构造时调用。业务对象仍然使用普通初始化器。
    /// 仅保存弱管理器和当前会话代次，不继承到派生任务，退出闭包即恢复外层来源。
    public func withServiceScope<T>(_ body: () throws -> T) throws -> T {
        try withWindowContext(.window, body)
    }

    /// 仅允许使用已经提交的独立服务缓存。入口要求窗口空闲，闭包返回前统一检查
    /// 包装器登记的错误。未预热的服务或延迟属性会拒绝本次交付，不隐式创建服务。
    public func withReadyInjection<T>(_ build: () throws -> T) throws -> T {
        guard scheduler.permitsCacheRead, currentOperation == nil else {
            throw ModoraError.injectionEnded
        }
        return try withWindowContext(.ready, build)
    }

    /// 同步嵌套时恢复外层窗口。即使构造闭包先保存对象再抛错，失效的凭据也不能
    /// 再读取缓存。应用级来源单独安装，不进入这条临时窗口路径。
    private func withWindowContext<T>(
        _ access: ServiceAccessContext.Access,
        _ body: () throws -> T
    ) throws -> T {
        guard acceptsInput, !isDisconnected, InjectionContext.constructingContext == nil else {
            throw ModoraError.injectionEnded
        }
        let previous = ServiceAccessContext.current
        let source = ServiceAccessContext(self, access: access)
        ServiceAccessContext.current = source
        defer { ServiceAccessContext.current = previous }
        do {
            let result = try body()
            if let failure = source.failure { throw failure }
            guard source.generation == contextGeneration, acceptsInput, !isDisconnected else {
                throw ModoraError.injectionEnded
            }
            try source.recordRoot(result, in: self)
            return result
        } catch {
            source.failure = ModoraError.injectionEnded
            throw error
        }
    }

    /// 先读已提交快照。只有窗口空闲时才启动同步工厂事务，绝不接管挂起中的导航事务。
    /// 不允许同步读隐式启动需要异步 prepare 的业务模块。
    func resolveOnDemand<T>(
        _ type: T.Type,
        optional: Bool,
        authorization: () throws -> Void
    ) throws -> T? {
        do { return try readyService(type, optional: optional) } catch InjectionError.notReady {}
        // 取消任务的 defer 仍可读取已提交的有效缓存。只有创建新服务才要求写权限，
        // 因此取消检查放在缓存未命中之后，并在提交前复核工厂内部触发的取消。
        try Task.checkCancellation()
        guard currentOperation == nil, scheduler.permitsCacheRead || pendingUI?.waiting == true,
            serviceContainer.generation == contextGeneration
        else {
            throw InjectionError.notReady(type)
        }
        let transaction = OperationTransaction(
            root: ObjectIdentifier(type),
            intent: .start,
            manager: self
        )
        transaction.synchronousServicesOnly = true
        beginTransaction(
            transaction,
            category: .service,
            operation: .service,
            source: OperationOrigin.current
        )
        defer { finishTransaction(transaction) }
        return try OperationOrigin.$current.withValue(transaction.origin) {
            let context = ServiceResolver.makeContext(
                in: self,
                for: nil,
                transaction: transaction,
                page: nil
            )
            defer { context.close() }
            do {
                try transaction.validate(in: self)
                let result = try context.resolve(type)
                try transaction.validate(in: self)
                try transaction.checkBudget()
                // 同步工厂也可能重入宿主并撤销授权。提交前复核，失败时回滚整条依赖链。
                try authorization()
                try Task.checkCancellation()
                transaction.commit(in: self)
                return result
            } catch {
                transaction.rollback(in: self, error: error)
                throw error
            }
        }
    }
}

extension ServiceAccessContext {
    /// 来源在构造时固定，工厂在首次读取时执行。访问前后都核对有效性，防止失效后交付。
    @discardableResult
    func authorize<T>(_ type: T.Type) throws -> ModoraManager {
        if let failure { throw failure }
        guard let manager, manager.acceptsInput, !manager.isDisconnected else {
            throw ModoraError.injectionEnded
        }
        if access == .application {
            guard Self.application === self else { throw ModoraError.injectionEnded }
        } else {
            guard generation == manager.contextGeneration,
                Self.permitsRead(from: manager)
            else { throw ModoraError.injectionEnded }
        }
        // 预热模式由 resolve 校验登记时的工厂身份，不允许在这里创建服务。
        guard onDemand else { return manager }
        let key = ObjectIdentifier(type)
        guard !manager.catalog.services.conflicts.contains(key) else {
            throw ModoraError.duplicateService(type)
        }
        guard let entry = manager.catalog.services.entries[key] else { return manager }
        guard case .factory(let descriptor) = entry, descriptor.module == nil else {
            throw InjectionError.notReady(type)
        }
        let scope = try descriptor.factory.definition().scope
        guard scope == .application || (access == .window && (scope == .session || scope == .scene))
        else {
            throw InjectionError.notReady(type)
        }
        return manager
    }

    func load<T>(_ type: T.Type, demand: LazyServiceDemand) async throws -> T {
        try Task.checkCancellation()
        let manager = try authorize(type)
        let value = try await manager.serviceRequest(
            type,
            page: nil,
            demand: demand,
            authorization: {
                try self.authorize(type)
            }
        ) { try $0.resolve(type) }
        try authorize(type)
        return value
    }
}
