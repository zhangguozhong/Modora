import Foundation
import ModoraDeepLink
import ModoraTesting
import XCTest

private enum Channel: String { case message, web }

@DeepLink("/v12/direct")
private struct DirectLink: ModuleRoute {
    let id: Int
    let note: String?
}

private struct Invoice: DeepLinkExportable {
    // 外部允许两个入站地址。出站始终使用一个稳定路径，敏感的临时上下文不在白名单内。
    static var canonicalPath: String { "/order/detail" }
    let localToken = UUID()
    var linkParameters: [String: String] {
        var result = ["orderID": String(id)]
        result["source"] = channel?.rawValue
        if edit { result["edit"] = String(edit) }
        return result
    }

    let id: Int
    let channel: Channel?
    let edit: Bool
}

@DeepLinkProvider
private enum InvoiceLinks {
    @DeepLink(
        "/order/detail",
        "/v12/orders/:orderID",
        aliases: ["id": "orderID", "channel": "source"]
    )
    static func detail(id: Int, channel: Channel? = nil, edit: Bool = false) -> Invoice {
        Invoice(id: id, channel: channel, edit: edit)
    }
}

@RouteProvider
private enum InvoiceRoutes {
    @Route
    static func invoice(_ route: Invoice) -> Int { route.id }
    @Route
    static func direct(_ route: DirectLink) -> Int { route.id }
}

@MainActor
private final class CheckAccess: RouteInterceptor {
    var origins: [RouteOrigin] = []
    var approved = false
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        origins.append(context.origin)
        if let item = context.route as? Invoice {
            return .redirect(DirectLink(id: item.id, note: nil))
        }
        return approved ? .allow : .suspend(RouteRequirement("access"))
    }
}

@MainActor
final class LinkFlowTests: XCTestCase {
    let base = "myapp://app"
    func testExplicitOutboundFieldsAndAliases() throws {
        let resolver = try DeepLinkResolver(origins: [base])
        for id in 10086..<10586 {
            let request = Invoice(
                id: id,
                channel: id.isMultiple(of: 2) ? .message : nil,
                edit: id.isMultiple(of: 3)
            )
            let url = try resolver.url(for: request)
            if id == 10086 {
                XCTAssertEqual(
                    url.absoluteString,
                    base + "/order/detail?edit=true&orderID=10086&source=message"
                )
            }
            XCTAssertFalse(url.absoluteString.contains(request.localToken.uuidString))
            let decoded = try XCTUnwrap(resolver.route(for: url) as? Invoice)
            XCTAssertEqual(decoded.linkParameters, request.linkParameters)
            XCTAssertNotEqual(decoded.localToken, request.localToken)
        }
        let order = Invoice(id: 10086, channel: .message, edit: false)
        XCTAssertEqual(
            try resolver.url(for: order).absoluteString,
            base + "/order/detail?orderID=10086&source=message"
        )
        XCTAssertThrowsError(
            try resolver.route(for: URL(string: base + "/order/detail?orderID=2&orderID=3")!)
        )
        XCTAssertThrowsError(
            try resolver.route(for: URL(string: base + "/order/detail?orderID=2&localToken=x")!)
        )
    }

    func testQueryAndPath() throws {
        let resolver = try DeepLinkResolver(origins: [base])
        for path in [
            "/order/detail?orderID=10086&source=message", "/v12/orders/10086?source=message"
        ] {
            let item = try XCTUnwrap(resolver.route(for: URL(string: base + path)!) as? Invoice)
            XCTAssertEqual(item.id, 10086)
            XCTAssertEqual(item.channel, .message)
            XCTAssertFalse(item.edit)
        }
        for bad in [
            "/order/detail", "/v12/orders/x", "/v12/orders/1?source=bad", "/v12/orders/1?orderID=1",
            "/v12/orders/1?edit=abc", "/v12/orders/1?x=1&%78=2", "/v12/orders/1?edit=",
            "/v12/orders/1?unexpected=x"
        ] {
            XCTAssertThrowsError(try resolver.route(for: URL(string: base + bad)!))
        }
        let direct = try XCTUnwrap(
            resolver.route(for: URL(string: base + "/v12/direct?id=5&note=a+b%252F")!)
                as? DirectLink
        )
        XCTAssertEqual(direct.note, "a+b%2F")
    }

    func testResumeAndReset() async throws {
        let links = try DeepLinkResolver(origins: [base])
        for reset in [true, false] {
            let manager = ModoraManager.testing(types: [InvoiceRoutes.self])
            let access = CheckAccess()
            var ticket: RouteSuspension?
            var options = RouteReviewOptions()
            options.permitsExternalRedirect = { _, target in target is DirectLink }
            manager.setRouteInterceptors([access], options: options) { ticket = $0 }
            let waiting = Task {
                try await manager.open(URL(string: base + "/order/detail?orderID=2")!, using: links)
            }
            for _ in 0..<1000 where ticket == nil { await Task.yield() }
            let handle = try XCTUnwrap(ticket)
            await manager.waitUntilIdle()
            XCTAssertNil(manager.currentPage)
            XCTAssertEqual(access.origins, [.deepLink, .deepLink])
            if reset {
                manager.resetSession()
                XCTAssertFalse(handle.resume())
                do {
                    _ = try await waiting.value
                    XCTFail()
                } catch {}
            } else {
                access.approved = true
                XCTAssertTrue(handle.resume())
                XCTAssertFalse(handle.resume())
                _ = try await waiting.value
                XCTAssertEqual(manager.currentPage as? Int, 2)
                XCTAssertEqual(access.origins.last, .deepLink)
            }
        }
    }
}

extension DirectLink: CoalescingRoute {
    var coalescingKey: AnyHashable { id }
}
extension LinkFlowTests {
    func testIndependentCancellation() async throws {
        let manager = ModoraManager.testing(types: [InvoiceRoutes.self])
        let item = DirectLink(id: 12, note: nil)
        let a = manager.submit(item)
        let b = manager.submit(item)
        let c = manager.submit(item)
        b.cancel()
        let first = try await a.value()
        let last = try await c.value()
        XCTAssertEqual(first, last)
        do {
            _ = try await b.value()
            XCTFail()
        } catch is CancellationError {}
    }
}

private struct RefreshLink: ActionRoute {}
@RouteProvider
private enum RefreshProvider {
    @Route
    static func run(_ route: RefreshLink) -> Void {}
}

@MainActor
private final class Rule: RouteInterceptor {
    var decide: @MainActor (RouteInterceptionContext) async throws -> RouteDecision
    init(_ decide: @escaping @MainActor (RouteInterceptionContext) async throws -> RouteDecision) {
        self.decide = decide
    }
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        try await decide(context)
    }
}

extension LinkFlowTests {
    func testLimitsAndOrigins() throws {
        var policy = DeepLinkPolicy()
        policy.maximumFieldBytes = 8
        policy.includes = { $0 == DirectLink.self }
        let resolver = try DeepLinkResolver(origins: [base], policy: policy)
        for path in [
            "/order/detail?orderID=1", "/v12/direct?id=1&note=123456789", "/v12/direct?id=3&note=%",
            "/v12/direct?id=%FF", "/v12/direct?id=2&id=3", "/v12/direct?id=1&note=%00",
            "/v12/direct?id=1#f"
        ] {
            XCTAssertThrowsError(try resolver.route(forString: base + path), path)
        }
        XCTAssertNoThrow(try resolver.route(forString: base + "/v12/direct?id=1"))
    }

    func testResultAndActionCannotRedirect() async throws {
        let manager = ModoraManager.testing(types: [InvoiceRoutes.self, RefreshProvider.self])
        let item = DirectLink(id: 1, note: nil)
        manager.setRouteInterceptors([Rule { _ in .redirect(item) }])
        do {
            _ = try await manager.resolve(item, as: Int.self)
            XCTFail()
        } catch { XCTAssertEqual(error as? RouteAccessError, .incompatibleDecision) }
        do {
            try await manager.perform(RefreshLink())
            XCTFail()
        } catch { XCTAssertEqual(error as? RouteAccessError, .incompatibleDecision) }
        do {
            _ = try await manager.openAndWait(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? RouteAccessError, .redirectLoop) }
        manager.setRouteInterceptors([Rule { _ in .allow }])
        try await manager.perform(RefreshLink())
        let value = try await manager.resolve(item, as: Int.self)
        XCTAssertEqual(value, 1)
        XCTAssertNil(manager.currentPage)
    }

    func testExternalRedirectDeniedByDefault() async throws {
        let manager = ModoraManager.testing(types: [InvoiceRoutes.self])
        manager.setRouteInterceptors([CheckAccess()])
        let links = try DeepLinkResolver(origins: [base])
        do {
            _ = try await manager.open(URL(string: base + "/order/detail?orderID=1")!, using: links)
            XCTFail()
        } catch { XCTAssertEqual(error as? RouteAccessError, .denied) }
        XCTAssertNil(manager.currentPage)
    }

    func testTimeoutAndPolicyReplacement() async throws {
        let manager = ModoraManager.testing(types: [InvoiceRoutes.self])
        let recorder = EventRecorder<RouteReviewEvent>()
        var options = RouteReviewOptions()
        options.observe = recorder.record
        options.checkTimeout = 0.01
        let item = DirectLink(id: 1, note: nil)
        manager.setRouteInterceptors(
            [
                Rule { _ in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    return .allow
                }
            ],
            options: options
        )
        do {
            _ = try await manager.openAndWait(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? RouteAccessError, .timeout) }
        for _ in 0..<1000 where recorder.events.count < 2 { await Task.yield() }
        XCTAssertEqual(recorder.drain().map(\.state), [.checking, .failed])
        var ticket: RouteSuspension?
        manager.setRouteInterceptors([CheckAccess()]) { ticket = $0 }
        let pending = manager.submit(item)
        for _ in 0..<1000 where ticket == nil { await Task.yield() }
        let handle = try XCTUnwrap(ticket)
        manager.setRouteInterceptors([])
        XCTAssertTrue(pending.isFinished)
        XCTAssertFalse(handle.resume())
        XCTAssertNil(manager.currentPage)
    }

    func testWindowIsolationAndReplacement() async throws {
        let a = ModoraManager.testing(types: [InvoiceRoutes.self, RefreshProvider.self])
        let b = ModoraManager.testing(types: [InvoiceRoutes.self])
        let access = CheckAccess()
        var tickets: [RouteSuspension] = []
        for manager in [a, b] { manager.setRouteInterceptors([access]) { tickets.append($0) } }
        let first = a.submit(DirectLink(id: 1, note: nil))
        for _ in 0..<1000 where tickets.count < 1 { await Task.yield() }
        let second = b.submit(DirectLink(id: 2, note: nil))
        for _ in 0..<1000 where tickets.count < 2 { await Task.yield() }
        let last = a.submit(DirectLink(id: 3, note: nil))
        for _ in 0..<1000 where tickets.count < 3 { await Task.yield() }
        guard tickets.count == 3 else {
            XCTFail()
            return
        }
        XCTAssertFalse(tickets[0].resume())
        do {
            _ = try await first.value()
            XCTFail()
        } catch { XCTAssertEqual(error as? RequestFailure, .replaced) }
        access.approved = true
        try await a.perform(RefreshLink())
        XCTAssertTrue(tickets[2].resume())
        _ = try await last.value()
        XCTAssertEqual(a.currentPage as? Int, 3)
        XCTAssertNil(b.currentPage)
        XCTAssertTrue(tickets[1].cancel())
        XCTAssertTrue(second.isFinished)
    }
}

extension LinkFlowTests {
    func testIdleReentryAndSlowCancellation() async throws {
        let manager = ModoraManager.testing(types: [InvoiceRoutes.self])
        let other = ModoraManager.testing(types: [InvoiceRoutes.self])
        let item = DirectLink(id: 9, note: nil)
        manager.setRouteInterceptors([
            Rule { [weak other] _ in
                await Task.yield()
                other?.open(item)
                return .allow
            }
        ])
        manager.open(item)
        await manager.waitUntilIdle()
        await other.waitUntilIdle()
        XCTAssertNil(other.currentPage)
        XCTAssertEqual(manager.currentPage as? Int, 9)
        var continuation: CheckedContinuation<Void, Never>?
        manager.setRouteInterceptors([
            Rule { context in
                if (context.route as? DirectLink)?.id == 1 {
                    await withCheckedContinuation { continuation = $0 }
                }
                return .allow
            }
        ])
        let slow = manager.submit(DirectLink(id: 1, note: nil))
        for _ in 0..<1000 where continuation == nil { await Task.yield() }
        let waiting = try XCTUnwrap(continuation)
        _ = try await manager.openAndWait(DirectLink(id: 2, note: nil))
        slow.cancel()
        await manager.waitUntilIdle()
        waiting.resume()
        await Task.yield()
        XCTAssertEqual(manager.currentPage as? Int, 2)
    }

    func testTotalBudgetAndCapacity() async throws {
        let manager = ModoraManager.testing(types: [InvoiceRoutes.self]) {
            $0.configuration.maximumPendingRequests = 1
            $0.configuration.timeout.total = 0.1
        }
        var ticket: RouteSuspension?
        manager.setRouteInterceptors([CheckAccess()]) { ticket = $0 }
        let pending = manager.submit(DirectLink(id: 1, note: nil))
        await manager.waitUntilIdle()
        let handle = try XCTUnwrap(ticket)
        do {
            _ = try await manager.openAndWait(DirectLink(id: 2, note: nil))
            XCTFail()
        } catch { XCTAssertEqual(error as? RequestFailure, .capacity) }
        do {
            _ = try await pending.value()
            XCTFail()
        } catch { XCTAssertEqual(error as? RequestFailure, .totalTimeout) }
        XCTAssertFalse(handle.resume())
        XCTAssertNil(manager.currentPage)
    }
}

extension LinkFlowTests {
    func testDeferredReviewAndUnload() async throws {
        let manager = ModoraManager.testing(types: [InvoiceRoutes.self]) {
            $0.configuration.navigation.timing = .whenActive
        }
        let access = CheckAccess()
        var ticket: RouteSuspension?
        manager.setRouteInterceptors([access]) { ticket = $0 }
        manager.connect(SceneContext())
        manager.transition(to: .background)
        await manager.waitUntilIdle()
        let request = manager.submit(DirectLink(id: 1, note: nil))
        await manager.waitUntilIdle()
        XCTAssertTrue(access.origins.isEmpty)
        manager.transition(to: .foregroundActive)
        await manager.waitUntilIdle()
        let handle = try XCTUnwrap(ticket)
        manager.unload(try XCTUnwrap(manager.descriptor(for: InvoiceRoutes.self)))
        await manager.waitUntilIdle()
        XCTAssertFalse(handle.resume())
        XCTAssertTrue(request.isFinished)
        XCTAssertNil(manager.currentPage)
    }

    func testCredentialDoesNotSurviveDisconnect() async throws {
        let manager = ModoraManager.testing(types: [InvoiceRoutes.self])
        manager.connect(SceneContext())
        manager.transition(to: .foregroundActive)
        var ticket: RouteSuspension?
        manager.setRouteInterceptors([CheckAccess()]) { ticket = $0 }
        let pending = manager.submit(DirectLink(id: 1, note: nil))
        await manager.waitUntilIdle()
        let handle = try XCTUnwrap(ticket)
        manager.transition(to: .unattached)
        manager.connect(SceneContext())
        manager.transition(to: .foregroundActive)
        await manager.waitUntilIdle()
        XCTAssertTrue(pending.isFinished)
        XCTAssertFalse(handle.resume())
        XCTAssertNil(manager.currentPage)
    }

    func testManagerRetirementSettlesParkedRequest() async throws {
        var manager: ModoraManager? = ModoraManager.testing(types: [InvoiceRoutes.self])
        weak var weakManager: ModoraManager?
        weakManager = manager
        var ticket: RouteSuspension?
        manager?.setRouteInterceptors([CheckAccess()]) { ticket = $0 }
        let request = try XCTUnwrap(manager?.submit(DirectLink(id: 1, note: nil)))
        await manager?.waitUntilIdle()
        let handle = try XCTUnwrap(ticket)
        manager = nil
        for _ in 0..<100 where !request.isFinished { await Task.yield() }
        XCTAssertNil(weakManager)
        XCTAssertFalse(handle.resume())
        XCTAssertTrue(request.isFinished)
    }
}

extension LinkFlowTests {
    func testManagerRetirementSettlesActivationWait() async throws {
        var manager: ModoraManager? = ModoraManager.testing(types: [InvoiceRoutes.self]) {
            $0.configuration.navigation.timing = .whenActive
        }
        manager?.connect(SceneContext())
        manager?.transition(to: .background)
        await manager?.waitUntilIdle()
        let request = try XCTUnwrap(manager?.submit(DirectLink(id: 1, note: nil)))
        await manager?.waitUntilIdle()
        XCTAssertFalse(request.isFinished)
        manager = nil
        for _ in 0..<100 where !request.isFinished { await Task.yield() }
        XCTAssertTrue(request.isFinished)
    }
}

extension LinkFlowTests {
    func testReviewOrderAndMetrics() async throws {
        for order in [RouteReviewOrder.latestOnly, .submissionOrder, .completionOrder] {
            let manager = ModoraManager.testing(types: [InvoiceRoutes.self])
            var delayed: CheckedContinuation<Void, Never>?
            var finishedSecond = false
            var options = RouteReviewOptions()
            options.order = order
            let events = EventRecorder<RequestEvent>()
            let reviews = EventRecorder<RouteReviewEvent>()
            manager.onRequestEvent = events.record
            options.observe = reviews.record
            manager.setRouteInterceptors(
                [
                    Rule { context in
                        if (context.route as? DirectLink)?.id == 1 {
                            await withCheckedContinuation { delayed = $0 }
                        } else {
                            finishedSecond = true
                        }
                        return .allow
                    }
                ],
                options: options
            )
            let first = manager.submit(DirectLink(id: 1, note: nil))
            for _ in 0..<1000 where delayed == nil { await Task.yield() }
            let blocker = try XCTUnwrap(delayed)
            let second = manager.submit(DirectLink(id: 2, note: nil))
            for _ in 0..<1000 where !finishedSecond { await Task.yield() }
            if order == .submissionOrder {
                XCTAssertFalse(second.isFinished)
            } else {
                _ = try await second.value()
            }
            blocker.resume()
            await manager.waitUntilIdle()
            _ = try await second.value()
            if order == .latestOnly {
                do {
                    _ = try await first.value()
                    XCTFail()
                } catch { XCTAssertEqual(error as? RequestFailure, .replaced) }
            } else {
                _ = try await first.value()
            }
            XCTAssertEqual(manager.currentPage as? Int, order == .completionOrder ? 1 : 2)
            for _ in 0..<1000 where events.events.count < 2 { await Task.yield() }
            XCTAssertEqual(events.events.count, 2)
            for event in events.events {
                XCTAssertGreaterThan(event.reviewDuration, 0)
                XCTAssertLessThanOrEqual(
                    event.queueDuration + event.reviewDuration + event.suspensionDuration
                        + event.activationDuration + event.executionDuration,
                    event.elapsed + 0.000001
                )
            }
            if order == .latestOnly {
                XCTAssertTrue(reviews.events.contains { $0.failure == .replaced })
            }
        }
    }

    func testSuspensionDurationAndReason() async throws {
        let manager = ModoraManager.testing(types: [InvoiceRoutes.self])
        var options = RouteReviewOptions()
        let events = EventRecorder<RequestEvent>()
        let reviews = EventRecorder<RouteReviewEvent>()
        options.suspensionTimeout = 0.015
        options.observe = reviews.record
        manager.onRequestEvent = events.record
        manager.setRouteInterceptors([CheckAccess()], options: options) { _ in }
        do {
            _ = try await manager.openAndWait(DirectLink(id: 1, note: nil))
            XCTFail()
        } catch { XCTAssertEqual(error as? RouteAccessError, .timeout) }
        for _ in 0..<1000 where events.events.isEmpty || reviews.events.last?.state != .failed {
            await Task.yield()
        }
        let event = try XCTUnwrap(events.events.last)
        XCTAssertGreaterThan(event.suspensionDuration, 0)
        XCTAssertEqual(event.executionDuration, 0)
        XCTAssertEqual(reviews.events.last?.failure, .suspensionTimeout)
    }
}

extension LinkFlowTests {
    /// 取消排在首位的请求必须立即唤醒已批准的下一项，不能等待不合作的业务检查返回。
    func testCancelledHeadReleasesFollowerAndOtherWindow() async throws {
        let first = ModoraManager.testing(types: [InvoiceRoutes.self])
        let other = ModoraManager.testing(types: [InvoiceRoutes.self])
        var options = RouteReviewOptions()
        options.order = .submissionOrder
        var delayed: CheckedContinuation<Void, Never>?
        var ready = false
        let gate = Rule { context in
            if (context.route as? DirectLink)?.id == 1 {
                await withCheckedContinuation { delayed = $0 }
            } else {
                ready = true
            }
            return .allow
        }
        for manager in [first, other] { manager.setRouteInterceptors([gate], options: options) }
        let head = first.submit(DirectLink(id: 1, note: nil))
        for _ in 0..<1000 where delayed == nil { await Task.yield() }
        let handler = try XCTUnwrap(delayed)
        defer { handler.resume() }
        let next = first.submit(DirectLink(id: 2, note: nil))
        for _ in 0..<1000 where !ready { await Task.yield() }
        _ = try await other.openAndWait(DirectLink(id: 3, note: nil))
        XCTAssertNil(first.currentPage)
        head.cancel()
        await first.waitUntilIdle()
        XCTAssertTrue(next.isFinished)
        XCTAssertEqual(first.currentPage as? Int, 2)
        XCTAssertEqual(other.currentPage as? Int, 3)
    }

    func testPausedRequestDoesNotBlockLoginOrIsReplaced() async throws {
        for order in [RouteReviewOrder.latestOnly, .submissionOrder] {
            let manager = ModoraManager.testing(types: [InvoiceRoutes.self, RefreshProvider.self])
            var options = RouteReviewOptions()
            options.order = order
            var ticket: RouteSuspension?
            var granted = false
            manager.setRouteInterceptors(
                [
                    Rule { context in
                        if !granted && (context.route as? DirectLink)?.id == 1 {
                            return .suspend(RouteRequirement("access"))
                        }
                        return .allow
                    }
                ],
                options: options
            ) { ticket = $0 }
            let old = manager.submit(DirectLink(id: 1, note: nil))
            await manager.waitUntilIdle()
            let handle = try XCTUnwrap(ticket)
            try await manager.perform(RefreshLink())
            XCTAssertFalse(old.isFinished)
            _ = try await manager.openAndWait(DirectLink(id: 2, note: nil))
            granted = true
            if order == .latestOnly {
                XCTAssertFalse(handle.resume())
                do {
                    _ = try await old.value()
                    XCTFail()
                } catch { XCTAssertEqual(error as? RequestFailure, .replaced) }
            } else {
                XCTAssertTrue(handle.resume())
                _ = try await old.value()
            }
            XCTAssertEqual(manager.currentPage as? Int, order == .latestOnly ? 2 : 1)
        }
    }
}
