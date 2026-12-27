import Foundation

extension ModoraManager {
    /// 先验证唯一目的地，再交给统一的激活入口执行权限检查、注入与页面构建。
    func presentRoute(_ route: any ModuleRoute) async {
        let type = Swift.type(of: route)
        let key = ObjectIdentifier(type)
        guard !moduleCatalog.invalidRoutes.contains(key) else {
            reportError(.duplicateRoute(type))
            return
        }
        guard let (entry, _) = moduleCatalog.routes[key] else {
            reportError(.routeNotFound(type))
            return
        }
        if canNavigate {
            await activate(entry, intent: .present(route: route, navigation: .push))
        }
    }

    /// 路由只弱持有管理器，通过代次和页面令牌识别所属事务，不捕获事务快照。
    func render(
        _ item: ModuleDescriptor,
        module: any ApplicationModule,
        route: (any ModuleRoute)?,
        navigation: ActivationIntent.Navigation,
        transaction: ModuleActivationTransaction
    ) throws {
        guard let app = module as? any SubApplication else {
            throw ModoraError.notNavigable(item.type)
        }
        let epoch = transaction.generation
        let token = UUID()
        transaction.renderingToken = token
        // 允许页面构建期间发起下一次跳转。页面被替换后，旧闭包携带的令牌随即失效。
        let router = ModuleRouter { [weak self] request in
            guard let self, self.contextGeneration == epoch,
                self.activation?.renderingToken == token || self.presentation?.token == token
            else {
                return
            }
            if self.activation?.renderingToken == token {
                self.activation?.pendingRedirects.append(request)
            } else {
                self.open(request)
            }
        }
        let next: Any
        if let route,
            let (_, target) = moduleCatalog.routes[ObjectIdentifier(Swift.type(of: route))]
        {
            do {
                next = try target.render(app, route, router)
            } catch {
                throw ModoraError.routeFailed(route: Swift.type(of: route), underlying: error)
            }
            appendLog(for: item, message: "路由 \(Swift.type(of: route))")
        } else {
            next = app.home(router)
        }
        // publish 入口统一检查代次，保留业务回调前后的校验。
        try publish(
            item,
            app: app,
            route: route,
            page: next,
            token: token,
            navigation: navigation,
            transaction: transaction
        )
        transaction.renderingToken = nil
        if transaction.isCurrent(in: self) {
            for redirect in transaction.pendingRedirects {
                open(redirect)
            }
        }
    }

    /// 所有 will 回调都允许业务重入。历史、共享服务和新页面只在最终校验后提交。
    func publish(
        _ item: ModuleDescriptor,
        app: any SubApplication,
        route: (any ModuleRoute)?,
        page: Any,
        token: UUID,
        navigation: ActivationIntent.Navigation,
        transaction: ModuleActivationTransaction
    ) throws {
        let prior = presentation
        let previous = prior.flatMap {
            modulesByID[$0.id]
        }
        // 同一子应用内切换参数路由会生成新页面，但不重复触发子应用级退出和进入。
        let entering = prior?.id != item.id
        try transaction.validate(in: self)
        if entering {
            if let old = previous {
                announceExit(old)
                try transaction.validate(in: self)
            }
            app.subAppWillEnter()
            try transaction.validate(in: self)
            if let old = previous {
                exitModule(old, announce: false)
            }
            try transaction.validate(in: self)
        }
        lastError = nil
        try transaction.validate(in: self)
        // 返回目标已由调度器从历史末尾读取。等页面构建和进入前检查通过再移除记录，
        // 这样路由构建抛错时仍可重试。连续打开同一首页不额外增加返回层级。
        if navigation == .pop {
            _ = history.popLast()
        } else if let prior, let previous, entering || route != nil || prior.route != nil {
            history.append((previous, prior.route))
            if history.count > configuration.maximumHistoryCount {
                history.removeFirst()
            }
        }
        canGoBack = !history.isEmpty
        try transaction.validate(in: self)
        applicationContext.serviceStore.commit(serviceContainer.application.values)
        // 这里先发布给现有容器。随后 subAppDidEnter 仍可能请求登出，注入的导航器会在
        // 命令结束时核对事务代次，过滤掉本次进入期间已经失效的页面。
        presentation = ModulePresentation(
            id: item.id,
            route: route,
            token: token,
            page: page is Void ? nil : page,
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
        (instances[item.id] as? SubApplicationLifecycle)?.subAppWillExit()
    }

    /// 结束当前页面的逻辑展示，模块实例仍可按保留策略继续存在。
    /// 跨模块切换已提前调用 announceExit，此时传入 false，避免重复触发退出前回调。
    func exitModule(_ item: ModuleDescriptor, announce: Bool = true) {
        if announce {
            announceExit(item)
        }
        exitingToken = nil
        presentation = nil
        moduleStates[item.id] = .inactive
        dispatchLifecycleEvent(.exit, to: item)
    }
}
