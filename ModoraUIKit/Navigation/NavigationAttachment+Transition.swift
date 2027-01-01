#if canImport(UIKit)
import ModoraCore
import UIKit
import ModoraRouter
import ModoraPresentation

extension NavigationAttachment {
    private func waitForDisplayFrame(hostWindow: UIWindow?) async throws {
        guard let rate = hostWindow?.windowScene?.screen.maximumFramesPerSecond, rate > 0 else {
            throw CancellationError()
        }
        try await Task.sleep(nanoseconds: NSEC_PER_SEC / UInt64(rate))
    }
    /// 直接推入真实控制器。失败时只有物理栈仍完全等于候选快照才能还原，避免覆盖宿主的新页面。
    func stage(_ page: VC) async throws -> @MainActor (Bool) -> Void {
        // 刚移交宿主时，前缀已恢复，但 UIKit 可能尚未把根页挂回窗口。
        let start = ProcessInfo.processInfo.systemUptime
        while valid, let navigationController = nav,
            navigationController.topViewController?.viewIfLoaded?.window == nil,
            navigationController.viewControllers.map(ObjectIdentifier.init) == expected,
            ProcessInfo.processInfo.systemUptime - start < transitionBudget
        {
            try await waitForDisplayFrame(hostWindow: window)
        }
        if managed.isEmpty, let navigationController = nav, !pending, valid {
            guard !navigationController.viewControllers.contains(where: { rejected.contains($0) })
            else {
                throw CancellationError()
            }
            expected = navigationController.viewControllers.map(ObjectIdentifier.init)
            prefix = expected
        }
        guard valid, !suspended, !pending, let navigationController = nav, let hostWindow = window,
            VisibleControllerResolver.locate(hostWindow) === navigationController.topViewController,
            navigationController.viewControllers.map(ObjectIdentifier.init) == expected
        else { throw CancellationError() }
        let prior = navigationController.viewControllers, old = managed
        let restoring = prior.firstIndex(where: { $0 === page })
        guard let ownerManager = manager, ownerManager.navigationAttachment === self else {
            throw CancellationError()
        }
        let target: [UIViewController]
        if let restoring {
            guard ownerManager.pendingPages == nil,
                ownerManager.retainedPresentations.contains(where: { ($0.page as? VC) === page })
            else { throw CancellationError() }
            target = Array(prior[...restoring])
        } else {
            guard let projection = ownerManager.pendingPages as? [UIViewController],
                projection.last === page,
                page.parent == nil, page.presentingViewController == nil, !rejected.contains(page),
                projection.count <= ownerManager.retentionDepth + 1,
                ownerManager.occupancy - managed.count + projection.count <= limit,
                Set(projection.map(ObjectIdentifier.init)).count == projection.count,
                !prior.contains(where: { $0 === page })
            else { throw CancellationError() }
            target = Array(prior.prefix(prefix.count)) + projection
        }
        let ids = target.map(ObjectIdentifier.init)
        guard Set(ids).count == ids.count else { throw CancellationError() }
        let appendOnly =
            target.count == prior.count + 1
            && target.dropLast().elementsEqual(prior, by: { $0 === $1 })
        let operationID = UUID()
        staged = ids
        operation = operationID
        pending = true
        rejected.remove(page)
        managed.insert(ObjectIdentifier(page))
        // 在原生 push 之前封住手势与系统返回按钮。viewWillAppear 同步执行时，
        // 不能依赖转场结束后才到达的 didShow。失败只归还本次操作修改的设置。
        // 允许离开与允许预览是两条独立约束。当前页在追加后才成为历史，
        // 预提交阶段的 permitsBackMenu 尚未包含它，必须在此单独校验。
        let controlled =
            session.preparingControlledReturn || !ownerManager.permitsBackMenu
            || (appendOnly && ownerManager.visibleIsProtected)
        let oldHidden = page.navigationItem.hidesBackButton
        let oldGesture = navigationController.interactivePopGestureRecognizer?.isEnabled
        if controlled {
            page.navigationItem.hidesBackButton = true
            navigationController.interactivePopGestureRecognizer?.isEnabled = false
        }
        if restoring == nil && appendOnly {
            navigationController.pushViewController(page, animated: animate)
            if animate { navigationController.view.layoutIfNeeded() }
        } else {
            navigationController.setViewControllers(target, animated: false)
        }
        var cancelled = false
        navigationController.transitionCoordinator?.animate(alongsideTransition: nil) { context in
            cancelled = context.isCancelled
        }
        // 以转场结束和实际挂载为准。只在本次操作预算内等待布局，不建立常驻定时器。
        let deadline = start + transitionBudget
        while (navigationController.transitionCoordinator != nil
            || (valid && page.viewIfLoaded?.window !== hostWindow))
            && ProcessInfo.processInfo.systemUptime < deadline && !Task.isCancelled
        {
            try? await waitForDisplayFrame(hostWindow: hostWindow)
        }
        let finish: @MainActor (Bool) -> Void = { [weak self] ok in
            guard let self, self.operation == operationID, self.owns else { return }
            self.staged = nil
            self.operation = nil
            self.pending = false
            defer { self.events.changed() }
            if ok {

                self.expected = ids
                self.managed.formIntersection(ids)
                self.updateBackNavigationPolicy()
                return
            }
            if controlled {
                page.navigationItem.hidesBackButton = oldHidden
                if let oldGesture {
                    navigationController.interactivePopGestureRecognizer?.isEnabled = oldGesture
                }
            }
            if restoring == nil {
                self.rejected.add(page)
                self.managed = old
            }
            if self.owns && navigationController.transitionCoordinator == nil
                && navigationController.viewControllers.map(ObjectIdentifier.init) == ids
            {
                navigationController.setViewControllers(prior, animated: false)
                self.managed = old
            }
            if !self.active {
                self.cleanup()
                if self.closing, let key = self.key {
                    self.closing = false
                    self.session.close(key)
                }
            } else if !self.valid {
                self.close()
            } else {
                self.reconcileStack()
            }
        }
        guard valid, !suspended, !Task.isCancelled, !cancelled,
            navigationController.transitionCoordinator == nil,
            navigationController.viewControllers.map(ObjectIdentifier.init) == ids,
            page.viewIfLoaded?.window === hostWindow,
            navigationController.topViewController === page
        else {
            finish(false)
            throw CancellationError()
        }
        return finish
    }
}
#endif
