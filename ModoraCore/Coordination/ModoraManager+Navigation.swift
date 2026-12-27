import Foundation

extension ModoraManager {
    /// 先验证唯一目的地，再交给统一的激活入口执行权限检查、注入与页面构建。
    func presentRoute(_ route: any ModuleRoute) async {
        let type = Swift.type(of: route)
        let entry: ModuleDescriptor
        let destination: ModuleDestination
        switch catalog.routes.lookup(type) {
        case .failure(let error):
            reportError(error)
            return
        case .success(let match):
            entry = match.registration
            destination = match.destination
        }
        guard !destination.isAction else {
            reportError(.notNavigable(entry.type))
            return
        }
        await activate(
            entry,
            intent: .present(route: route, navigation: .push),
            destination: destination
        )
    }

    /// 路由只弱持有管理器，通过代次和页面令牌识别所属事务，不捕获事务快照。
    func render(
        _ item: ModuleDescriptor,
        module: (any ApplicationModule)?,
        destination: ModuleDestination?,
        route: (any ModuleRoute)?,
        navigation: ActivationIntent.Navigation,
        transaction: OperationTransaction
    ) async throws {
        let app = module as? any SubApplication
        let epoch = transaction.generation
        let token = UUID()
        transaction.renderingToken = token
        // 允许页面构建期间发起下一次跳转。页面被替换后，旧路由器携带的令牌随即失效。
        let router = ModuleRouter(manager: self, token: token, generation: epoch)
        var pendingServices: InjectionContext?
        // 只有路由方法或可注入页面需要创建作用域。普通首页和旧式路由保留直接构建路径。
        func pageServices() -> InjectionContext {
            if let pendingServices {
                return pendingServices
            }
            let scope = PageScope(owner: item)
            transaction.candidatePage = scope
            let services = ServiceResolver.makeContext(
                in: self,
                for: item,
                transaction: transaction,
                page: scope
            )
            services.router = router
            pendingServices = services
            return services
        }
        let next: Any
        do {
            // 页面构建同步完成，随后关闭解析器。只允许传出已绑定的对象或页面路由器。
            defer {
                if let scope = transaction.candidatePage, let services = pendingServices {
                    scope.cleanup = services.cleanup
                    scope.providers = services.dependencies
                    scope.moduleProviders = services.persistentProviders
                    services.close()
                }
            }
            if let route {
                let type = Swift.type(of: route)
                let key = ObjectIdentifier(type)
                // 激活和目录变更由同一窗口队列串行执行。本次打开复用已验证目标；
                // 返回历史只保存请求，须在当前目录重新验证。跨代次请求由事务校验拦截。
                let target: ModuleDestination
                if let destination {
                    target = destination
                } else {
                    let historical = try catalog.routes.lookup(type).get()
                    guard historical.registration.id == item.id, !historical.destination.isAction
                    else {
                        throw ModoraError.routeNotFound(type)
                    }
                    target = historical.destination
                }
                do {
                    next = try withModuleCallback(item.id) {
                        try RouteBuilder.render(
                            target,
                            module: module,
                            route: route,
                            router: router,
                            services: pageServices
                        )
                    }
                } catch let error as ModoraError {
                    throw error
                } catch {
                    throw ModoraError.routeFailed(route: type, underlying: error)
                }
                if let source = catalog.routes.source(for: key) {
                    pageServices().dependencies.insert(source)
                }
                appendLog(for: item, message: "路由 \(type)")
            } else if let app {
                next = withModuleCallback(item.id) {
                    app.home(router)
                }
            } else {
                throw ModoraError.notNavigable(item.type)
            }
            try transaction.validate(in: self)
            try RouteBuilder.bind(next, services: pageServices())
        }
        // 页面可能引入模块初始化时尚未请求的服务。等待新增依赖完成 prepare 再发布。
        if !transaction.pendingInstances.isEmpty {
            try transaction.validate(in: self)
            try await transaction.prepare(in: self)
        }
        try transaction.validate(in: self)
        try publish(
            item,
            app: app,
            route: route,
            page: next,
            router: router,
            token: token,
            navigation: navigation,
            transaction: transaction
        )
        transaction.renderingToken = nil
        if transaction.isCurrent(in: self) {
            for redirect in transaction.pendingRedirects {
                enqueue(.route(redirect, router))
            }
        }
    }

    /// willEnter 在提交前确认候选页面，willExit 属于已提交切换的清理阶段。
    func publish(
        _ item: ModuleDescriptor,
        app: (any SubApplication)?,
        route: (any ModuleRoute)?,
        page: Any,
        router: ModuleRouter,
        token: UUID,
        navigation: ActivationIntent.Navigation,
        transaction: OperationTransaction
    ) throws {
        let prior = presentation
        let previous = prior.flatMap {
            modulesByID[$0.id]
        }
        // 同一子应用内切换参数路由会生成新页面，但不重复触发子应用级退出和进入。
        let entering = prior?.id != item.id
        try transaction.validate(in: self)
        if entering {
            // 候选页面仍可拒绝进入。先验证候选，避免旧页面收到无法撤销的退出通知。
            withModuleCallback(item.id) {
                app?.subAppWillEnter()
            }
            try transaction.validate(in: self)
        }
        if lastError != nil {
            lastError = nil
        }
        try transaction.validate(in: self)
        // 返回目标已由调度器从历史末尾读取。等页面构建和进入前检查通过再移除记录，
        // 这样路由构建抛错时仍可重试。连续打开同一首页不额外增加返回层级。
        // 先完成所有可失败的验证。退出旧页以后不再从候选快照回滚历史。
        transaction.hasCommittedPresentation = true
        transaction.commit(in: self)
        if entering, let old = previous {
            // 退出意图从提交点开始不可回滚，回调中的重置仍由下方代次检查接管。
            exitModule(old)
        }
        guard transaction.generation == contextGeneration else {
            transaction.candidatePage?.release()
            transaction.candidatePage = nil
            return
        }
        history.commit(
            navigation,
            previous: previous,
            prior: prior,
            route: route,
            entering: entering,
            limit: configuration.maximumHistoryCount
        )
        if canGoBack != !history.isEmpty {
            canGoBack = !history.isEmpty
        }
        guard transaction.generation == contextGeneration else {
            transaction.candidatePage?.release()
            transaction.candidatePage = nil
            return
        }
        // 这里先发布给现有容器。随后 subAppDidEnter 仍可能请求登出，注入的导航器会在
        // 命令结束时核对事务代次，过滤掉本次进入期间已经失效的页面。
        dependencies.replacePageScope(transaction.candidatePage)
        transaction.candidatePage = nil
        standalonePresentation = item.routeProvider == nil ? nil : item
        presentation = ModulePresentation(
            id: item.id,
            route: route,
            token: token,
            page: page is Void ? nil : page,
            router: router,
            generation: transaction.generation
        )
        if entering && transaction.isCurrent(in: self) {
            moduleStates[item.id] = .active
            if transaction.isCurrent(in: self) {
                dispatchLifecycleEvent(.enter, to: item)
            }
        }
    }

    /// willExit 内可能发出重置或断开。后续清理复用相同页面标识，每页只通知一次。
    func announceExit(_ item: ModuleDescriptor) {
        guard let token = presentationID, token != exitingToken else {
            return
        }
        exitingToken = token
        withModuleCallback(item.id) {
            (instances[item.id] as? SubApplicationLifecycle)?.subAppWillExit()
        }
    }

    /// 结束当前页面的逻辑展示，模块实例仍可按保留策略继续存在。
    /// 所有退出均从此处发出意图通知。候选进入失败时不会抵达此处。
    func exitModule(_ item: ModuleDescriptor) {
        announceExit(item)
        exitingToken = nil
        standalonePresentation = nil
        presentation = nil
        dependencies.replacePageScope(nil)
        moduleStates[item.id] = .inactive
        dispatchLifecycleEvent(.exit, to: item)
    }
}
