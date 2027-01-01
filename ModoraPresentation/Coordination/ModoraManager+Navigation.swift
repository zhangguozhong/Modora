import ModoraCore
import Foundation

extension ModoraManager: PresentationOperations {
    /// 路由只弱持有管理器，通过代次和页面令牌识别所属事务，不捕获事务快照。
    package func render(
        _ item: ModuleDescriptor,
        module: (any ApplicationModule)?,
        destination: ModuleDestination?,
        route: (any ModuleRoute)?,
        navigation: ActivationIntent.Navigation,
        transaction: OperationTransaction
    ) async throws {
        let app = module as? any ApplicationEntry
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
            let scope = ResourceScope(owner: item)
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
            let start = transaction.timingStart
            defer { transaction.record(\.construction, since: start) }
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
                    next = try pageServices().checkedBuild {
                        try withModuleCallback(item.id) {
                            try RouteBuilder.render(
                                target,
                                module: module,
                                route: route,
                                router: router,
                                services: pageServices
                            )
                        }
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
                next = try pageServices().checkedBuild {
                    withModuleCallback(item.id) { app.home(router) }
                }
            } else {
                throw ModoraError.notNavigable(item.type)
            }
            try transaction.validate(in: self)
            try pageServices().finishConstruction(next)
        }
        // 页面可能引入模块初始化时尚未请求的服务。等待新增依赖完成 prepare 再发布。
        if transaction.hasPendingInstances {
            try transaction.validate(in: self)
            try await transaction.prepare(in: self)
        }
        try transaction.validate(in: self)
        // 仅真正切换子应用才进入校验。独立路由、同一子应用换页和纯预热均不触发。
        // 必须在页面追加的依赖准备完成后、任何正式生命周期通知之前等待校验。
        if let app, presentation?.id != item.id {
            let start = transaction.timingStart
            defer { transaction.record(\.validation, since: start) }
            try await requireModules().validateEntry(
                app,
                item: item,
                route: route,
                transaction: transaction
            )
            try transaction.validate(in: self)
        }
        if let r = scheduler.running, r.isNavigation, r.submittedAfterPop != lastConfirmedPop {
            throw RequestFailure.replaced
        }
        if let fallback = scheduler.running?.fallback {
            guard fallbackStamp == fallback, presentation == nil,
                transaction.pendingRedirects.isEmpty
            else { throw RequestFailure.replaced }
        }
        try validateDeparture()
        // 预提交和最终发布共享同一份保留决策，重建返回不能把已丢弃的访问投影到 UIKit。
        let replacing = scheduler.running?.replaceTop == true
        // 只有显式的页面请求能跨所有者压栈。打开子应用首页继续走原切换流程。
        let layered =
            supportsRetainedVisits
            && (configuration.navigation.retainsSubApplications
                || (standalonePresentation != nil && item.routeSource != nil))
        let same = presentation?.id == item.id
        let shouldRetain =
            !replacing && presentation != nil && retentionDepth > 0
            && navigation == .push
            && (same ? (route != nil || presentation?.route != nil) : layered && route != nil)
        if replacing && !same && !retainedEntries.isEmpty { throw RequestFailure.unavailable }
        if shouldRetain && retainedEntries.count >= retentionDepth { throw RequestFailure.capacity }
        // SwiftUI 与 UIKit 使用同一次访问的目标身份。跨入口的轻量历史也按同一规则计算。
        let candidatePolicy = SceneOrigin.$reviewing.withValue(true) {
            navigationPolicy(for: item, route: route, target: scheduler.running?.destinationID)
        }
        // 普通 Swift 以及自定义同步导航器无需复制历史，也不创建 UI 确认任务。
        if navigator is HostCheckpoint {
            var projection: [Any] =
                replacing || shouldRetain ? retainedEntries.compactMap { $0.view.page } : []
            if shouldRetain, let page = presentation?.page { projection.append(page) }
            projection.append(next)
            var ids = (replacing || shouldRetain) ? retainedEntries.map { $0.view.token } : []
            if shouldRetain, let id = presentation?.token { ids.append(id) }
            let path = ids + [token]
            try await awaitHost(
                next,
                transaction,
                projected: projection,
                path: path,
                policy: candidatePolicy
            )
        }
        defer { settlePresentation(transaction) }
        try publish(
            item,
            app: app,
            route: route,
            page: next,
            router: router,
            token: token,
            replacing: replacing,
            shouldRetain: shouldRetain,
            expectedPolicy: candidatePolicy,
            navigation: navigation,
            transaction: transaction
        )
        transaction.renderingToken = nil
        let jobs = transaction.firstJobs
        transaction.firstJobs = []
        if transaction.isCurrent(in: self), presentationID == token {
            if !jobs.isEmpty, let request = scheduler.running {
                let previous = request.hostSettlement
                request.hostSettlement = { ok in
                    previous?(ok)
                    if ok { for action in jobs { router.task(action) } }
                }
            } else {
                for action in jobs { router.task(action) }
            }
        }
        if transaction.isCurrent(in: self) {
            for redirect in transaction.pendingRedirects {
                enqueue(.route(redirect, router))
            }
        }
    }

    /// 提交阶段不再挂起。正式通知不可撤销，普通重入请求排队，强制失效则阻止继续展示。
    package func publish(
        _ item: ModuleDescriptor,
        app: (any ApplicationEntry)?,
        route: (any ModuleRoute)?,
        page: Any,
        router: ModuleRouter,
        token: UUID,
        replacing: Bool,
        shouldRetain: Bool,
        expectedPolicy: NavigationPolicy,
        navigation: ActivationIntent.Navigation,
        transaction: OperationTransaction
    ) throws {
        let prior = presentation
        let previous = prior.flatMap {
            modulesByID[$0.id]
        }
        // 同一子应用内切换参数路由会生成新页面，但不重复触发子应用级退出和进入。
        let switching = prior?.id != item.id && !shouldRetain
        let entering = prior?.id != item.id && liveVisits[item.id] == nil
        try transaction.validate(in: self)
        if lastError != nil {
            lastError = nil
        }
        try transaction.validate(in: self)
        // 返回目标已由调度器从历史末尾读取。等页面构建和进入前检查通过再移除记录，
        // 这样路由构建抛错时仍可重试。连续打开同一首页不额外增加返回层级。
        // 先完成所有可失败的验证。退出旧页以后不再从候选快照回滚历史。
        // 策略读取发生在事务提交之前。重建旧访问也保留原策略下限，不能随参数对象改变而降级。
        let policy = SceneOrigin.$reviewing.withValue(true) {
            navigationPolicy(for: item, route: route, target: scheduler.running?.destinationID)
        }
        try transaction.validate(in: self)
        try validateDeparture()
        guard policy == expectedPolicy else { throw RequestFailure.replaced }
        if let request = scheduler.running, request.isNavigation {
            (navigator as? HostCheckpoint)?.checkHost()
            if request.submittedAfterPop != lastConfirmedPop
                || pendingNative != request.nativeReceipt || navigationHostClosed
            {
                throw RequestFailure.replaced
            }
        }
        try transaction.checkBudget()
        try transaction.validate(in: self)
        try validateDeparture()
        try finishPresentation(transaction)
        transaction.commit(in: self)
        registerVisit(item, scope: transaction.candidatePage)
        if !shouldRetain {
            if !replacing && !retainedEntries.isEmpty { discardRetainedPages() }
            invalidatePageSubscription()
        }
        if entering || switching {
            // 旧页先交出独占资源。announceExit 用展示令牌去重，exitModule 可安全复用它。
            if switching, let old = previous {
                announceExit(old)
            }
            if entering, transaction.isCurrent(in: self), let app {
                withModuleCallback(item.id) {
                    app.subAppWillEnter()
                }
            }
            // 即使 will 回调中发生重置，也要完整结束旧页，避免重复退出或悬挂作用域。
            if switching, let old = previous {
                exitModule(old)
            }
        }
        guard transaction.generation == contextGeneration else {
            transaction.candidatePage?.release()
            transaction.candidatePage = nil
            return
        }
        // willEnter 允许同步登出或断窗。必须等代次检查通过后再移交旧作用域与
        // 结果通道，否则重置既找不到旧展示，也无法从历史中取消它。
        var retained: PresentationEntry?
        if shouldRetain, let prior {
            retained = PresentationEntry(
                view: prior,
                scope: dependencies.detach(),
                reply: pageCompletion,
                receiver: receiver
            )
            pageCompletion = nil
        }
        // 替换只结束栈顶。批量返回在提交点一次性消费目标及其上方的记录。
        if !replacing {
            history.commit(
                navigation,
                previous: previous,
                prior: prior,
                route: route,
                entering: entering,
                limit: configuration.navigation.maximumHistoryCount,
                retained: retained,
                target: scheduler.running?.destinationID
            )
        }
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
        // 同一入口换页时，replacePageScope 会同步执行旧页 onRelease。
        // 它可能触发登出或换窗。新作用域已经移交，必须通过依赖跟踪器摘除，
        // 避免过期页面短暂出现在 pageChanges 中，或让下一次重置重复清理。
        guard transaction.isCurrent(in: self) else {
            dependencies.replacePageScope(nil)
            return
        }
        standalonePresentation = item.routeSource == nil ? nil : item
        receiver = scheduler.running?.receiver
        presentation = ModulePresentation(
            id: item.id,
            route: route,
            token: token,
            page: page is Void ? nil : page,
            router: router,
            generation: transaction.generation,
            navigationPolicy: policy
        )
        if entering && item.routeSource == nil && transaction.isCurrent(in: self) {
            moduleStates[item.id] = .active
            if transaction.isCurrent(in: self) {
                moduleOperations?.dispatchLifecycleEvent(.enter, to: item)
            }
        }
    }

    /// willExit 内可能发出重置或断开。后续清理复用相同页面标识，每页只通知一次。
    package func announceExit(_ item: ModuleDescriptor) {
        guard liveVisits[item.id, default: 0] <= 1, let token = presentationID,
            token != exitingToken
        else {
            return
        }
        exitingToken = token
        // 在退出通知和同模块换页的清理回调之前撤销旧订阅。候选事务失败不会抵达这里。
        invalidatePageSubscription()
        withModuleCallback(item.id) {
            (instances[item.id] as? SubApplicationLifecycle)?.subAppWillExit()
        }
    }

    /// 结束当前页面的逻辑展示，模块实例仍可按保留策略继续存在。
    /// 所有退出均从此处发出意图通知。候选进入失败时不会抵达此处。
    package func exitModule(_ item: ModuleDescriptor) {
        let last = liveVisits[item.id, default: 0] <= 1
        announceExit(item)
        exitingToken = nil
        standalonePresentation = nil
        presentation = nil
        if last { moduleStates[item.id] = .inactive }
        dependencies.replacePageScope(nil)
        guard last else { return }
        moduleOperations?.dispatchLifecycleEvent(.exit, to: item)
    }
}

extension ModoraManager {
    /// 自定义单页导航器和纯 Swift 项目没有物理栈确认能力，继续按原有策略重建。
    private var supportsRetainedVisits: Bool {
        (navigator as? NavigationSession)?.captureNative != nil
    }

    /// 仅在宿主确认、事务提交后登记。先登记新访问，再移除旧访问，避免
    /// 从 B 显式切回 A 首页时先清空 A 的历史，造成虚假的退出和再次进入。
    private func registerVisit(_ item: ModuleDescriptor, scope: ResourceScope?) {
        guard configuration.navigation.retainsSubApplications, item.isSubApp,
            let scope, supportsRetainedVisits
        else { return }
        liveVisits[item.id, default: 0] += 1
        scope.endVisit = { [weak self] in
            self?.endVisit(item)
        }
    }

    /// 关闭历史、隐藏栈或回退时，旧页面已从展示中摘除，不能再用当前栈顶判断来源。
    /// 正式切换已通过 exitModule 发出退出时，这里只扣减计数，避免重复派发。
    private func endVisit(_ item: ModuleDescriptor) {
        guard let count = liveVisits[item.id] else { return }
        if count > 1 {
            liveVisits[item.id] = count - 1
            return
        }
        liveVisits[item.id] = nil
        guard moduleStates[item.id] == .active else { return }
        withModuleCallback(item.id) {
            (instances[item.id] as? SubApplicationLifecycle)?.subAppWillExit()
        }
        moduleStates[item.id] = .inactive
        moduleOperations?.dispatchLifecycleEvent(.exit, to: item)
    }
}
