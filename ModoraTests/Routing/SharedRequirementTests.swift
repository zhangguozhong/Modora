import Foundation
import ModoraDeepLink
import ModoraTesting
import XCTest

@DeepLink("/shared-check/:id")
private struct ProtectedPage: ModuleRoute { let id: Int }
private struct Ping: ActionRoute {}

@RouteProvider
private enum SecurePages {
    @Route
    static func page(_ route: ProtectedPage) -> Int { route.id }
    @Route
    static func ping(_ route: Ping) {}
}

/// 由测试显式完成登录，以便在同一次登录中穿插取消、卸载和会话切换。
@MainActor
private final class AccessGate: RouteInterceptor {
    let login = RouteRequirement("authentication")
    var granted = false
    var calls = 0
    var origins: [RouteOrigin] = []
    var pending: [CheckedContinuation<Bool, Never>] = []
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        guard context.route is ProtectedPage else { return .allow }
        origins.append(context.origin)
        return granted ? .allow : .suspend(login)
    }
    func install(_ manager: ModoraManager) {
        var options = RouteReviewOptions()
        options.order = .submissionOrder
        options.coordinate(login) { [self] in
            calls += 1
            return await withCheckedContinuation { pending.append($0) }
        }
        manager.setRouteInterceptors([self], options: options)
    }
    func waitForLogin(_ count: Int = 1) async {
        for _ in 0..<1000 where pending.count < count { await Task.yield() }
        XCTAssertEqual(pending.count, count)
    }
    func complete(_ result: Bool) {
        let waiters = pending
        pending.removeAll()
        for waiter in waiters { waiter.resume(returning: result) }
    }
}

@MainActor
final class SharedRequirementTests: XCTestCase {
    func testShareOnceCancelOneAndRecheck() async throws {
        let manager = ModoraManager.testing(types: [SecurePages.self])
        let gate = AccessGate()
        gate.install(manager)
        let requests = (1...3).map { manager.submit(ProtectedPage(id: $0)) }
        await manager.waitUntilIdle()
        await gate.waitForLogin()
        requests[0].cancel()
        try await manager.perform(Ping())
        XCTAssertNil(manager.currentPage)
        gate.granted = true
        gate.complete(true)
        do {
            _ = try await requests[0].value()
            XCTFail()
        } catch is CancellationError {}
        for request in requests.dropFirst() { _ = try await request.value() }
        XCTAssertEqual(gate.calls, 1)
        XCTAssertEqual(gate.origins.count, 5)
        XCTAssertEqual(manager.currentPage as? Int, 3)
    }

    func testWindowsAndSessionAreIndependent() async throws {
        let gate = AccessGate()
        let managers = (0..<2).map { _ in ModoraManager.testing(types: [SecurePages.self]) }
        let requests = managers.map { manager in
            gate.install(manager)
            return manager.submit(ProtectedPage(id: 1))
        }
        await gate.waitForLogin(2)
        managers[0].resetSession()
        gate.granted = true
        gate.complete(true)
        _ = try await requests[1].value()
        XCTAssertTrue(requests[0].isFinished)
        XCTAssertNil(managers[0].currentPage)
        XCTAssertEqual(managers[1].currentPage as? Int, 1)
    }

    func testRefusalSettlesAllAndAllowsRetry() async throws {
        let manager = ModoraManager.testing(types: [SecurePages.self])
        let gate = AccessGate()
        gate.install(manager)
        let requests = (1...2).map { manager.submit(ProtectedPage(id: $0)) }
        await manager.waitUntilIdle()
        await gate.waitForLogin()
        gate.complete(false)
        for request in requests {
            do {
                _ = try await request.value()
                XCTFail()
            } catch { XCTAssertEqual(error as? RouteAccessError, .denied) }
        }
        let retry = manager.submit(ProtectedPage(id: 3))
        await gate.waitForLogin()
        gate.granted = true
        gate.complete(true)
        _ = try await retry.value()
        XCTAssertEqual(gate.calls, 2)
    }
}

extension SharedRequirementTests {
    func testSuccessDoesNotGrantAccessOrLoop() async throws {
        let gate = AccessGate()
        let manager = ModoraManager.testing(types: [SecurePages.self])
        var options = RouteReviewOptions()
        options.coordinate(gate.login) {
            gate.calls += 1
            return true
        }
        manager.setRouteInterceptors([gate], options: options)
        do {
            _ = try await manager.openAndWait(ProtectedPage(id: 1))
            XCTFail()
        } catch { XCTAssertEqual(error as? RouteAccessError, .denied) }
        XCTAssertEqual(gate.calls, 1)
        XCTAssertNil(manager.currentPage)
    }
}

extension SharedRequirementTests {
    func testOldCallbackCannotResumeNewGroup() async throws {
        let gate = AccessGate()
        let manager = ModoraManager.testing(types: [SecurePages.self])
        gate.install(manager)
        let first = manager.submit(ProtectedPage(id: 1))
        await gate.waitForLogin()
        first.cancel()
        let next = manager.submit(ProtectedPage(id: 2))
        await gate.waitForLogin(2)
        guard gate.pending.count == 2 else {
            gate.complete(false)
            return
        }
        gate.pending.removeFirst().resume(returning: true)
        await Task.yield()
        await manager.waitUntilIdle()
        XCTAssertFalse(next.isFinished)
        gate.granted = true
        gate.complete(true)
        _ = try await next.value()
        XCTAssertEqual(manager.currentPage as? Int, 2)
    }

    func testSharedLoginSeparatesResolverAndInternalRequests() async throws {
        let manager = ModoraManager.testing(types: [SecurePages.self])
        let gate = AccessGate()
        gate.install(manager)
        let a = try DeepLinkResolver(origins: ["myapp://app"])
        let b = try DeepLinkResolver(origins: ["myapp://app"])
        let requests = [a, a, b].map { resolver in
            Task {
                try await manager.open(URL(string: "myapp://app/shared-check/5")!, using: resolver)
            }
        }
        let local = manager.submit(ProtectedPage(id: 3))
        for _ in 0..<1000 where gate.origins.count < 4 { await Task.yield() }
        await manager.waitUntilIdle()
        await gate.waitForLogin(3)
        gate.granted = true
        gate.complete(true)
        for request in requests { _ = try await request.value }
        _ = try await local.value()
        XCTAssertEqual(gate.calls, 3)
        XCTAssertEqual(gate.origins.filter { $0 == .deepLink }.count, 6)
    }

    func testTimeoutCancelsLastWaiterAndRevokesWrites() async throws {
        let manager = ModoraManager.testing(types: [SecurePages.self])
        let gate = AccessGate()
        var options = RouteReviewOptions()
        options.suspensionTimeout = 0.03
        var cancelled = false
        options.coordinate(gate.login) { [weak manager] in
            manager?.open(ProtectedPage(id: 2))
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch {
                cancelled = true
                throw error
            }
            return true
        }
        manager.setRouteInterceptors([gate], options: options)
        do {
            _ = try await manager.openAndWait(ProtectedPage(id: 1))
            XCTFail()
        } catch { XCTAssertEqual(error as? RouteAccessError, .timeout) }
        for _ in 0..<1000 where !cancelled { await Task.yield() }
        XCTAssertTrue(cancelled)
        XCTAssertEqual(gate.origins.count, 1)
        XCTAssertNil(manager.currentPage)
    }

    func testDisconnectAndPolicyReplacement() async throws {
        for disconnect in [true, false] {
            let manager = ModoraManager.testing(types: [SecurePages.self])
            let gate = AccessGate()
            gate.install(manager)
            manager.connect(SceneContext())
            manager.transition(to: .foregroundActive)
            await manager.waitUntilIdle()
            let request = manager.submit(ProtectedPage(id: 4))
            await gate.waitForLogin()
            if disconnect {
                manager.transition(to: .unattached)
                manager.connect(SceneContext())
                manager.transition(to: .foregroundActive)
            } else {
                manager.setRouteInterceptors([])
            }
            gate.granted = true
            gate.complete(true)
            await manager.waitUntilIdle()
            XCTAssertTrue(request.isFinished)
            XCTAssertNil(manager.currentPage)
        }
    }
}

private enum SignInFailure: Error { case interrupted }

extension SharedRequirementTests {
    func testHandlerFailureAndManualFallback() async throws {
        let gate = AccessGate()
        let manager = ModoraManager.testing(types: [SecurePages.self])
        var options = RouteReviewOptions()
        let recorder = EventRecorder<RouteReviewEvent>()
        options.observe = recorder.record
        options.coordinate(gate.login) { throw SignInFailure.interrupted }
        var manual: RouteSuspension?
        manager.setRouteInterceptors([gate], options: options) { manual = $0 }
        do {
            _ = try await manager.openAndWait(ProtectedPage(id: 1))
            XCTFail()
        } catch SignInFailure.interrupted {}
        for _ in 0..<1000 where recorder.events.last?.state != .failed { await Task.yield() }
        XCTAssertEqual(recorder.events.last?.failure, .other)
        XCTAssertNil(manual)
        var fallback = RouteReviewOptions()
        fallback.coordinate(RouteRequirement("another")) {
            XCTFail()
            return false
        }
        manager.setRouteInterceptors([gate], options: fallback) { manual = $0 }
        let request = manager.submit(ProtectedPage(id: 2))
        await manager.waitUntilIdle()
        gate.granted = true
        XCTAssertTrue(try XCTUnwrap(manual).resume())
        _ = try await request.value()
    }

    func testUnloadingTargetCancelsWholeWaitingGroup() async throws {
        let gate = AccessGate()
        let manager = ModoraManager.testing(types: [SecurePages.self])
        gate.install(manager)
        let requests = (1...3).map { manager.submit(ProtectedPage(id: $0)) }
        await manager.waitUntilIdle()
        await gate.waitForLogin()
        manager.unload(try XCTUnwrap(manager.descriptor(for: SecurePages.self)))
        await manager.waitUntilIdle()
        gate.granted = true
        gate.complete(true)
        await Task.yield()
        XCTAssertTrue(requests.allSatisfy { $0.isFinished })
        XCTAssertNil(manager.currentPage)
        XCTAssertEqual(manager.diagnosticSnapshot().scopeCount, 0)
    }

    func testDroppingManagerDoesNotRetainWaitingGroup() async throws {
        let gate = AccessGate()
        var manager: ModoraManager? = ModoraManager.testing(types: [SecurePages.self])
        weak var owner: ModoraManager?
        owner = manager
        gate.install(try XCTUnwrap(manager))
        let request = try XCTUnwrap(manager?.submit(ProtectedPage(id: 1)))
        await manager?.waitUntilIdle()
        await gate.waitForLogin()
        manager = nil
        for _ in 0..<1000 where !request.isFinished { await Task.yield() }
        XCTAssertNil(owner)
        XCTAssertTrue(request.isFinished)
        gate.complete(true)
    }
}

/// 故意延迟旧权限快照，确保另一个请求先完成登录。
@MainActor
private final class SlowAccess: RouteInterceptor {
    var ready = false
    var delayed: CheckedContinuation<Void, Never>?
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        if ready { return .allow }
        if (context.route as? ProtectedPage)?.id == 2 {
            await withCheckedContinuation { delayed = $0 }
        }
        return .suspend(RouteRequirement("login"))
    }
}

extension SharedRequirementTests {
    func testOldPolicyConsumesWindowBudgetUntilExit() async throws {
        let manager = ModoraManager.testing(types: [SecurePages.self]) {
            $0.configuration.taskLimits.perWindow = 1
        }
        let gate = AccessGate()
        gate.install(manager)
        let first = manager.submit(ProtectedPage(id: 1))
        await gate.waitForLogin()
        for i in 2...6 {
            gate.install(manager)
            let next = manager.submit(ProtectedPage(id: i))
            await manager.waitUntilIdle()
            for _ in 0..<100 where !next.isFinished { await Task.yield() }
            XCTAssertTrue(next.isFinished)
            if !next.isFinished { next.cancel() }
            do {
                _ = try await next.value()
                XCTFail()
            } catch { XCTAssertEqual(error as? RequestFailure, .capacity) }
        }
        XCTAssertTrue(first.isFinished)
        XCTAssertEqual(gate.calls, 1)
        gate.complete(false)
        await Task.yield()
        let retry = manager.submit(ProtectedPage(id: 7))
        await gate.waitForLogin()
        gate.granted = true
        gate.complete(true)
        _ = try await retry.value()
    }

    func testSlowDecisionAfterSuccessfulLoginRechecks() async throws {
        let manager = ModoraManager.testing(types: [SecurePages.self])
        let gate = SlowAccess()
        var options = RouteReviewOptions()
        var calls = 0
        var login: CheckedContinuation<Bool, Never>?
        options.coordinate(RouteRequirement("login")) {
            calls += 1
            if calls > 1 { return false }
            return await withCheckedContinuation { login = $0 }
        }
        manager.setRouteInterceptors([gate], options: options)
        let a = manager.submit(ProtectedPage(id: 1))
        let b = manager.submit(ProtectedPage(id: 2))
        for _ in 0..<1000 where login == nil || gate.delayed == nil { await Task.yield() }
        let signal = try XCTUnwrap(login)
        let pending = try XCTUnwrap(gate.delayed)
        gate.ready = true
        signal.resume(returning: true)
        _ = try await a.value()
        pending.resume()
        _ = try await b.value()
        XCTAssertEqual(calls, 1)
    }

    func testRepeatedConditionAtMinimumBudget() async throws {
        let manager = ModoraManager.testing(types: [SecurePages.self]) {
            $0.configuration.navigation.maximumNavigationHops = 1
        }
        let gate = AccessGate()
        var options = RouteReviewOptions()
        options.coordinate(gate.login) { true }
        manager.setRouteInterceptors([gate], options: options)
        do {
            _ = try await manager.openAndWait(ProtectedPage(id: 1))
            XCTFail()
        } catch { XCTAssertEqual(error as? RouteAccessError, .denied) }
    }
}

extension SharedRequirementTests {
    func testWindowReactivationAndLegacyReplacement() async throws {
        for policy in [RequirementRecovery.waitUntilActive, .followNavigation, .cancel] {
            let manager = ModoraManager.testing(types: [SecurePages.self]) {
                $0.configuration.navigation.timing = .whenActive
            }
            manager.connect(SceneContext())
            manager.transition(to: .foregroundActive)
            await manager.waitUntilIdle()
            let access = AccessGate()
            let gate = RequirementTestGate()
            let events = EventRecorder<RequirementEvent>()
            var options = RouteReviewOptions()
            options.order = .submissionOrder
            options.requirementRecovery = policy
            options.observeRequirement = events.record
            options.coordinate(access.login) { try await gate.wait() }
            manager.setRouteInterceptors([access], options: options)
            let first = manager.submit(ProtectedPage(id: 1))
            let last = manager.submit(ProtectedPage(id: 2))
            await manager.waitUntilIdle()
            try await gate.waitUntilStarted()
            manager.transition(to: .background)
            await manager.waitUntilIdle()
            access.granted = true
            gate.succeed()
            for _ in 0..<1000 where events.events.count < 3 { await Task.yield() }
            await manager.waitUntilIdle()
            XCTAssertNil(manager.currentPage)
            XCTAssertEqual(events.events.map(\.state), [.started, .joined, .completed])
            XCTAssertEqual(Set(events.events.map(\.id)).count, 1)
            XCTAssertEqual(gate.attempts, 1)
            if policy == .waitUntilActive { XCTAssertFalse(first.isFinished) }
            manager.transition(to: .foregroundActive)
            if policy == .cancel {
                for request in [first, last] {
                    do {
                        _ = try await request.value()
                        XCTFail()
                    } catch is CancellationError {}
                }
                continue
            }
            if policy == .followNavigation {
                do {
                    _ = try await first.value()
                    XCTFail()
                } catch { XCTAssertEqual(error as? RequestFailure, .replaced) }
            } else {
                _ = try await first.value()
            }
            _ = try await last.value()
            XCTAssertEqual(manager.currentPage as? Int, 2)
        }
    }
}

private struct ConditionalPage: ModuleRoute {
    let id: Int
    let release: @MainActor () -> Void
}
@RouteProvider
private enum ConditionalPages {
    @Route
    static func build(_ route: ConditionalPage, context: RouteContext) throws -> Int {
        try context.onRelease(route.release)
        if route.id == 2 { throw SignInFailure.interrupted }
        return route.id
    }
}

@MainActor
private final class SequentialAccess: RouteInterceptor {
    let login = RouteRequirement("login")
    let verification = RouteRequirement("verification")
    var signedIn = false
    var verified = false
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        if !signedIn { return .suspend(login) }
        if !verified { return .suspend(verification) }
        return .allow
    }
}

extension SharedRequirementTests {
    /// 同批请求经过两次共享处理后，第二项构建失败应只撤销自己的资源。
    func testSequentialRequirementsAndIndependentRollback() async throws {
        let manager = ModoraManager.testing(types: [ConditionalPages.self])
        let rule = SequentialAccess()
        let login = RequirementTestGate()
        let verification = RequirementTestGate()
        var options = RouteReviewOptions()
        options.order = .submissionOrder
        options.coordinate(rule.login) { try await login.wait() }
        options.coordinate(rule.verification) { try await verification.wait() }
        manager.setRouteInterceptors([rule], options: options)
        var released: [Int] = []
        let batch = (1...3).map { id in
            manager.submit(ConditionalPage(id: id) { released.append(id) })
        }
        await manager.waitUntilIdle()
        try await login.waitUntilStarted()
        rule.signedIn = true
        login.succeed()
        try await verification.waitUntilStarted()
        await manager.waitUntilIdle()
        XCTAssertTrue(released.isEmpty)
        XCTAssertNil(manager.currentPage)
        rule.verified = true
        verification.succeed()
        _ = try await batch[0].value()
        do {
            _ = try await batch[1].value()
            XCTFail()
        } catch ModoraError.routeFailed(_, let error) { XCTAssertTrue(error is SignInFailure) }
        _ = try await batch[2].value()
        XCTAssertEqual(manager.currentPage as? Int, 3)
        XCTAssertEqual(released.filter { $0 == 2 }.count, 1)
        XCTAssertFalse(released.contains(3))
        XCTAssertEqual(login.attempts, 1)
        XCTAssertEqual(verification.attempts, 1)
        manager.resetSession()
        await manager.waitUntilIdle()
        XCTAssertEqual(released.sorted(), [1, 2, 3])
    }

    func testCycleAfterVerificationDoesNotRestartLogin() async throws {
        let manager = ModoraManager.testing(types: [SecurePages.self])
        let rule = SequentialAccess()
        var options = RouteReviewOptions()
        var calls = 0
        options.coordinate(rule.login) {
            calls += 1
            rule.signedIn = true
            return true
        }
        options.coordinate(rule.verification) {
            rule.signedIn = false
            return true
        }
        manager.setRouteInterceptors([rule], options: options)
        do {
            _ = try await manager.openAndWait(ProtectedPage(id: 1))
            XCTFail()
        } catch { XCTAssertEqual(error as? RouteAccessError, .denied) }
        XCTAssertEqual(calls, 1)
    }

    /// 已完成登录、等待前台时仍要接收取消、卸载、重置、断窗与两种截止时间。
    func testParkedRequestsObserveWindowBoundariesAndDeadlines() async throws {
        enum Boundary: CaseIterable {
            case cancel, reset, disconnect, unload, replace, activation, total
        }
        for boundary in Boundary.allCases {
            let manager = ModoraManager.testing(types: [SecurePages.self]) {
                $0.configuration.timeout.navigationDeferral = boundary == .activation ? 0.05 : 2
                $0.configuration.timeout.total = boundary == .total ? 0.2 : 3
            }
            manager.connect(SceneContext())
            manager.transition(to: .foregroundActive)
            await manager.waitUntilIdle()
            let access = AccessGate()
            let login = RequirementTestGate()
            var options = RouteReviewOptions()
            var completed = false
            options.observeRequirement = { if $0.state == .completed { completed = true } }
            options.requirementRecovery = .waitUntilActive
            options.coordinate(access.login) { try await login.wait() }
            manager.setRouteInterceptors([access], options: options)
            let request = manager.submit(ProtectedPage(id: 1))
            try await login.waitUntilStarted()
            manager.transition(to: .background)
            await manager.waitUntilIdle()
            access.granted = true
            login.succeed()
            for _ in 0..<1000 where !completed { await Task.yield() }
            XCTAssertTrue(completed)
            switch boundary {
            case .cancel: request.cancel()
            case .reset: manager.resetSession()
            case .disconnect: manager.disconnect()
            case .unload: manager.unload(try XCTUnwrap(manager.descriptor(for: SecurePages.self)))
            case .replace: manager.setRouteInterceptors([])
            case .activation, .total: break
            }
            do {
                _ = try await request.value()
                XCTFail()
            } catch {
                switch boundary {
                case .activation: XCTAssertEqual(error as? RequestFailure, .activationTimeout)
                case .total: XCTAssertEqual(error as? RequestFailure, .totalTimeout)
                default: XCTAssertTrue(error is CancellationError)
                }
            }
            manager.transition(to: .foregroundActive)
            await manager.waitUntilIdle()
            XCTAssertNil(manager.currentPage)
            XCTAssertEqual(manager.diagnosticSnapshot().scopeCount, 0)
        }
    }

    func testTestGateCancellationAndFailure() async throws {
        let gate = RequirementTestGate()
        let first = Task { try await gate.wait() }
        try await gate.waitUntilStarted()
        let second = Task { try await gate.wait() }
        try await gate.waitUntilStarted(2)
        first.cancel()
        do {
            _ = try await first.value
            XCTFail()
        } catch is CancellationError {}
        XCTAssertEqual(gate.pendingCount, 1)
        gate.fail(SignInFailure.interrupted)
        do {
            _ = try await second.value
            XCTFail()
        } catch SignInFailure.interrupted {}
        XCTAssertEqual(gate.pendingCount, 0)
        let observer = Task { try await gate.waitUntilStarted(3) }
        observer.cancel()
        do {
            try await observer.value
            XCTFail()
        } catch is CancellationError {}
    }
}

@MainActor
private final class CancelProbe {
    var next: NavigationRequest?
    var nested: NavigationRequest?
    weak var manager: ModoraManager?
    func onCancel() {
        next?.cancel()
        nested = manager?.submit(ProtectedPage(id: 8))
    }
}

@MainActor
private final class RecoveryRule: RouteInterceptor {
    let login = RouteRequirement("login")
    let manual = RouteRequirement("manual")
    var manualRequired = false
    var authenticated = false
    var revoked = false
    var head: CheckedContinuation<Void, Never>?
    var reviewing: CheckedContinuation<Void, Never>?
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        guard let page = context.route as? ProtectedPage else { return .allow }
        if page.id == 1 {
            await withCheckedContinuation { head = $0 }
            return .allow
        }
        if !authenticated { return .suspend(login) }
        if manualRequired { return .suspend(manual) }
        if revoked { return .reject }
        if page.id == 2 { await withCheckedContinuation { reviewing = $0 } }
        return .allow
    }
}

extension SharedRequirementTests {
    func testSynchronousCancellationCannotWriteOrRetainReplacedRequest() async throws {
        let manager = ModoraManager.testing(types: [SecurePages.self]) {
            $0.configuration.taskLimits.perWindow = 1
        }
        let probe = CancelProbe()
        probe.manager = manager
        let gate = RequirementTestGate()
        let rule = AccessGate()
        var options = RouteReviewOptions()
        options.order = .latestOnly
        options.coordinate(rule.login) {
            try await withTaskCancellationHandler(
                operation: { try await gate.wait() },
                onCancel: {
                    MainActor.assumeIsolated { probe.onCancel() }
                }
            )
        }
        manager.setRouteInterceptors([rule], options: options)
        let first = manager.submit(ProtectedPage(id: 1))
        try await gate.waitUntilStarted()
        rule.granted = true
        probe.next = manager.submit(ProtectedPage(id: 2))
        await manager.waitUntilIdle()
        XCTAssertTrue(first.isFinished)
        XCTAssertTrue(probe.next?.isFinished == true)
        let nested = try XCTUnwrap(probe.nested)
        do {
            _ = try await nested.value()
            XCTFail()
        } catch ModoraError.injectionEnded {}
        _ = try await manager.openAndWait(ProtectedPage(id: 3))
        XCTAssertEqual(manager.currentPage as? Int, 3)
    }

    func testInactiveApprovalCannotSurviveOrderedQueue() async throws {
        for policy in [RequirementRecovery.waitUntilActive, .cancel] {
            let manager = ModoraManager.testing(types: [SecurePages.self]) {
                $0.configuration.timeout.total = 3
            }
            manager.connect(SceneContext())
            manager.transition(to: .foregroundActive)
            await manager.waitUntilIdle()
            let rule = RecoveryRule()
            var options = RouteReviewOptions()
            options.order = .submissionOrder
            options.requirementRecovery = policy
            options.coordinate(rule.login) {
                rule.authenticated = true
                return true
            }
            manager.setRouteInterceptors([rule], options: options)
            let first = manager.submit(ProtectedPage(id: 1))
            let second = manager.submit(ProtectedPage(id: 2))
            for _ in 0..<1000 where rule.reviewing == nil || rule.head == nil { await Task.yield() }
            let head = try XCTUnwrap(rule.head)
            let reviewing = try XCTUnwrap(rule.reviewing)
            manager.transition(to: .background)
            rule.revoked = true
            reviewing.resume()
            for _ in 0..<50 { await Task.yield() }
            manager.transition(to: .foregroundActive)
            for _ in 0..<1000 where manager.sceneActivationState != .foregroundActive {
                await Task.yield()
            }
            head.resume()
            _ = try await first.value()
            do {
                _ = try await second.value()
                XCTFail()
            } catch {
                if policy == .cancel {
                    XCTAssertTrue(error is CancellationError)
                } else {
                    XCTAssertEqual(error as? RouteAccessError, .denied)
                }
            }
            XCTAssertEqual(manager.currentPage as? Int, 1)
        }
    }

    func testManualTicketAfterSharedStepUsesOrdinaryNavigation() async throws {
        let manager = ModoraManager.testing(types: [SecurePages.self])
        manager.connect(SceneContext())
        manager.transition(to: .foregroundActive)
        await manager.waitUntilIdle()
        let rule = RecoveryRule()
        rule.manualRequired = true
        var options = RouteReviewOptions()
        options.requirementRecovery = .cancel
        options.coordinate(rule.login) {
            rule.authenticated = true
            return true
        }
        var ticket: RouteSuspension?
        manager.setRouteInterceptors([rule], options: options) { ticket = $0 }
        let request = manager.submit(ProtectedPage(id: 3))
        for _ in 0..<1000 where ticket == nil { await Task.yield() }
        let manual = try XCTUnwrap(ticket)
        manager.transition(to: .foregroundInactive)
        await manager.waitUntilIdle()
        rule.manualRequired = false
        XCTAssertTrue(manual.resume())
        _ = try await request.value()
    }
}
