// 每个客户端仅链接所选产品。使用真实注册记录，避免手工传入类型掩盖宏或链接器问题。
#if WITH_TESTING
import ModoraTesting
#endif
#if WITH_DEEPLINK
import ModoraDeepLink
import Foundation
@MainActor
private final class ClientAccess: RouteInterceptor {
    var ready = false
    func intercept(_ context: RouteInterceptionContext) async throws -> RouteDecision {
        await Task.yield()
        precondition(context.origin == .deepLink)
        return ready ? .allow : .suspend(RouteRequirement("login"))
    }
}
@Registered
final class ClientLink: DeepLinkMapping {
    static let pattern = "/external/:value"
    static func route(_ parameters: DeepLinkParameters) throws -> any ModuleRoute {
        External(value: try parameters.value("value"))
    }
}
@DeepLinkProvider
enum ClientLinks {
    @DeepLink("/external", aliases: ["value": "id"])
    static func external(value: Int) -> External { External(value: value) }
}
@DeepLink("/external-direct")
struct External: DeepLinkExportable {
    let value: Int
    static var canonicalPath: String { ClientLink.pattern }
    var linkParameters: [String: String] { ["value": String(value)] }
}
@RouteProvider
enum LinkProvider {
    @Route
    static func show(_ request: External) -> Int { request.value }
}
#endif
#if WITH_MODULE
import ModoraModule

@BizModule
@MainActor
final class ProbeDependency: BizModule {
    static var provides: [Any.Type] {
        [ProbeDependency.self]
    }
}

@SubApp
@MainActor
final class ProbeApp: SubApplication, SubApplicationEntryValidating {
    static var validations = 0
    func validateEntry() async throws {
        Self.validations += 1
    }

    #if WITH_SERVICE
    @Injected
    var service: ProbeService
    #endif

    // 单独引入 Module 也要能沿旧版 provides 声明创建上游实例。
    func inject(_ context: InjectionContext) throws {
        _ = try context.resolve(ProbeDependency.self)
    }

    func home(_ router: ModuleRouter) -> String {
        "home"
    }
}
#endif

#if WITH_SERVICE
import ModoraService

@Service
@MainActor
final class ProbeService {}
@MainActor
private final class ClientModel {
    @Injected
    var service: ProbeService
    @OptionalInjected
    var optional: ProbeService?
    @LazyInjected(ProbeService.self)
    var deferred
}
#endif

#if WITH_ROUTER
import ModoraRouter

struct ProbeRequest: TypedRoute, CallbackRoute, NavigationPolicyProviding {
    var navigationPolicy: NavigationPolicy { .standard }
    typealias Callbacks = (String) -> Void
    typealias Output = String
}

enum ProbeFailure: Error {
    case expected
}

struct ProbeAction: ActionRoute {
    let reject: Bool
    let release: @MainActor () -> Void
}

@RouteProvider
enum ProbeRoutes {
    @Route
    static func show(_ request: ProbeRequest, context: RouteContext) throws -> String {
        #if WITH_SERVICE
        _ = try context.resolve(ProbeService.self)
        #endif
        return "route"
    }

    @Route
    static func act(_ request: ProbeAction, context: RouteContext) throws {
        try context.onRelease(request.release)
        if request.reject {
            throw ProbeFailure.expected
        }
    }
}
#endif

@main
struct Client {
    @MainActor
    static func main() async throws {
        #if WITH_TESTING
        let manager = ModoraManager.testing()
        // 由真正的包外客户端验证观察入口，不能依赖包内访问权。
        let live = TestRecorder(manager)
        let stopped = TestRecorder(manager)
        stopped.stop()
        manager.connect(SceneContext())
        manager.transition(to: .foregroundActive)
        await manager.waitUntilIdle()
        precondition(live.lifecycle.count > 1 && stopped.lifecycle.count == 1)
        live.stop()
        do {
            _ = try await live.waitForRequest(timeout: 0) { _ in false }
            preconditionFailure("停止后不能再登记等待")
        } catch is CancellationError {}
        #else
        let manager = ModoraManager()
        #endif
        #if WITH_DEEPLINK
        let links = try DeepLinkResolver(origins: ["https://example.org"])
        let exported = try links.url(for: External(value: 7))
        precondition(exported.path == "/external/7")
        let access = ClientAccess()
        var options = RouteReviewOptions()
        options.order = .latestOnly
        manager.setRouteInterceptors([access], options: options) { ticket in
            access.ready = true
            precondition(ticket.resume() && !ticket.resume())
        }
        _ = try await manager.open(URL(string: "https://example.org/external/7")!, using: links)
        precondition(access.ready)
        access.ready = false
        options.coordinate(RouteRequirement("login")) {
            await Task.yield()
            access.ready = true
            return true
        }
        manager.setRouteInterceptors([access], options: options)
        _ = try await manager.open(URL(string: "https://example.org/external?id=7")!, using: links)
        precondition(access.ready)
        manager.setRouteInterceptors([])
        print("PASS: DeepLink + async review + coordinated login")
        precondition(manager.currentPage as? Int == 7)
        for path in ["/external?id=8", "/external-direct?value=8"] {
            _ = try await manager.open(URL(string: "https://example.org" + path)!, using: links)
            precondition(manager.currentPage as? Int == 8)
        }
        #endif
        precondition(manager.configurationIssues.isEmpty)
        #if WITH_SERVICE
        let original = try await manager.service(ProbeService.self)
        let same = try await manager.service(ProbeService.self)
        precondition(original === same)
        let direct = try manager.withServiceScope { ClientModel() }
        let loaded = try await direct.deferred.value
        let cached = try await direct.deferred.value
        precondition(direct.service === original && loaded === original && cached === original)
        let scoped = try await manager.make { ClientModel() }
        precondition(scoped.isValid && scoped.value.service === original)
        #endif
        #if WITH_MODULE
        guard let home = manager.descriptor(for: ProbeApp.self) else {
            fatalError("未发现子应用")
        }
        ProbeApp.validations = 0
        manager.open(home)
        await manager.waitUntilIdle()
        precondition(manager.currentPage as? String == "home")
        precondition(ProbeApp.validations == 1)
        precondition(manager.instances[ObjectIdentifier(ProbeDependency.self)] != nil)
        #if WITH_SERVICE
        precondition((manager.instances[home.id] as? ProbeApp)?.service === original)
        #endif
        #endif
        #if WITH_ROUTER
        // 作为独立外部客户编译，确保精确返回和保留策略不需要导入内部目标。
        var config = ModoraConfiguration()
        config.navigation.retention = .retained(maximumDepth: config.navigation.maximumHistoryCount)
        let stack = ModoraManager(configuration: config)
        let first = try await stack.openAndWait(ProbeRequest())
        _ = try await stack.openAndWait(ProbeRequest())
        let snapshot = stack.navigationPathSnapshot
        precondition(
            snapshot.ids.count == 2 && stack.allowsNativeBack(to: first, protectingContent: false)
        )
        stack.setNavigationFallback { _ in nil }
        stack.setBackHandler { _ in false }
        stack.popTo(first)
        await stack.waitUntilIdle()
        precondition(stack.presentationID != first && !stack.allowsNativeBack)
        stack.setBackHandler(nil)
        stack.popTo(first)
        await stack.waitUntilIdle()
        precondition(stack.presentationID == first && stack.retainedPresentations.isEmpty)
        let route = ProbeRequest()
        precondition(manager.canOpen(route))
        // 操作失败只撤销本次作用域，已有展示令牌保持不变，下一条操作仍可提交。
        let prior = manager.presentationID
        var releases = 0
        for reject in [true, false] {
            do {
                try await manager.perform(
                    ProbeAction(reject: reject) {
                        releases += 1
                    }
                )
                precondition(!reject)
            } catch ModoraError.routeFailed(_, let error) {
                precondition(reject && error is ProbeFailure)
            }
        }
        precondition(releases == 2 && manager.presentationID == prior)
        let result = try await manager.resolve(route)
        precondition(result == "route")
        var received: String?
        let request = manager.open(route) { received = $0 }
        _ = try await request.value()
        precondition(manager.currentRouter?.emit(ProbeRequest.self, value: result) == true)
        precondition(received == result)
        request.cancel()
        precondition(manager.currentRouter?.emit(ProbeRequest.self, value: result) == false)
        await manager.waitUntilIdle()
        precondition(manager.currentPage as? String == result)
        #if WITH_MODULE
        manager.goBack()
        await manager.waitUntilIdle()
        precondition(ProbeApp.validations == 2)
        precondition(manager.currentPage as? String == "home")
        #endif
        #endif
        manager.resetSession()
        #if WITH_SERVICE
        // 在用户切换的同一个同步调用栈内读缓存，不能让旧账号服务泄露给新对象。
        let pending = try manager.withServiceScope { ClientModel() }
        precondition(pending.optional == nil && direct.optional == nil)
        #endif
        await manager.waitUntilIdle()
        #if WITH_MODULE || WITH_ROUTER
        precondition(manager.currentPage == nil)
        #endif
        precondition(manager.instances.isEmpty)
        #if WITH_SERVICE
        manager.startSession()
        await manager.waitUntilIdle()
        let fresh = try await manager.service(ProbeService.self)
        precondition(fresh !== original && pending.optional === fresh)
        #endif
    }
}
