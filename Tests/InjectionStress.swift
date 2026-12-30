import ModoraService

@Service(scope: .page)
private final class PageToken {}

@MainActor
private final class PageModel {
    @Injected
    var token: PageToken
    @OptionalInjected
    var duplicate: PageToken?
    @LazyInjected(PageToken.self)
    var deferred
}

private final class SessionToken {}

@MainActor
private final class SessionModel {
    @Injected
    var token: SessionToken
    @OptionalInjected
    var duplicate: SessionToken?
    @LazyInjected(SessionToken.self)
    var deferred
}

/// 同一服务由三种包装器访问。模型和作用域各自只保留弱探针，避免测试本身干扰释放。
@main
struct InjectionStress {
    @MainActor
    static func main() async throws {
        let count = Int(CommandLine.arguments[1])!
        let windows = Int(CommandLine.arguments[2])!
        let factory = ServiceFactory(SessionToken.self, scope: .session) { SessionToken() }
        let managers = (0..<windows).map { _ in
            ModoraManager(types: [PageToken.self], services: [factory])
        }
        for i in 0..<count {
            let manager = managers[i % windows]
            // 普通对象即使跨过会话重置继续存活，也不能保留服务或重新解析新会话。
            weak var session: SessionToken?
            let direct = try manager.withServiceScope { SessionModel() }
            session = direct.token
            let same = try await direct.deferred.value === session
            precondition(same && session === direct.duplicate)
            manager.resetSession()
            let pending = try manager.withServiceScope { SessionModel() }
            precondition(direct.duplicate == nil && pending.duplicate == nil)
            await manager.waitUntilIdle()
            precondition(session == nil && direct.duplicate == nil)
            weak var model: PageModel?
            weak var token: PageToken?
            do {
                let scope = try await manager.make { PageModel() }
                model = scope.value
                token = scope.value.token
                let deferred = try await scope.value.deferred.value
                precondition(deferred === token && token === scope.value.duplicate)
                if (i / windows).isMultiple(of: 2) {
                    manager.resetSession()
                    await manager.waitUntilIdle()
                    precondition(!scope.isValid && (try? scope.value.$token.value()) == nil)
                }
            }
            await manager.waitUntilIdle()
            precondition(model == nil && token == nil)
        }
        print("injection iterations=\(count) windows=\(windows) retained=0")
    }
}
