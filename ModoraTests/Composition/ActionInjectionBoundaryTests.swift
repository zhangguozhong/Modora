import ModoraRouter
import ModoraService
import XCTest

private final class ActionToken {}
private final class StagedChild {}
private enum FactoryFailure: Error {
    case offline
}

@MainActor
private final class TemporaryModel {
    @OptionalInjected
    var token: ActionToken?
}

private struct DirectSend: ActionRoute {
    let send: @MainActor () -> Void
}

private struct ContextSend: ActionRoute {
    let send: @MainActor () -> Void
}

private struct DeclaredSend: ActionRoute {
    static var requiredServices: [Any.Type] {
        [ActionToken.self]
    }

    let send: @MainActor (ActionToken) -> Void
}

@RouteProvider
private enum ActionBoundaryRoutes {
    /// 无上下文的操作通过 directAction 执行。
    @Route
    static func direct(_ request: DirectSend) {
        if TemporaryModel().token == nil {
            request.send()
        }
    }

    /// 上下文参数让该方法使用常规操作路径。临时对象的可选依赖不能引入事后错误。
    @Route
    static func contextual(_ request: ContextSend, context: RouteContext) {
        if TemporaryModel().token == nil {
            request.send()
        }
    }

    /// 间接查找不会被路由宏预收集，必须使用契约的 requiredServices 预检。
    @Route
    static func declared(_ request: DeclaredSend, context: RouteContext) throws {
        request.send(try dependency(context))
    }

    @MainActor
    private static func dependency(_ context: RouteContext) throws -> ActionToken {
        try context.resolve(ActionToken.self)
    }
}

@MainActor
final class ActionInjectionBoundaryTests: XCTestCase {
    func testOptionalFallbackDoesNotFailAfterSending() async throws {
        var attempts = 0
        let manager = ModoraManager(
            types: [ActionBoundaryRoutes.self],
            services: [
                ServiceFactory(ActionToken.self, scope: .scene) { () throws -> ActionToken in
                    attempts += 1
                    throw FactoryFailure.offline
                }
            ]
        )
        var sends = 0
        try await manager.perform(DirectSend { sends += 1 })
        XCTAssertEqual(sends, 1)
        try await manager.perform(ContextSend { sends += 1 })
        XCTAssertEqual(sends, 2)
        // 操作没有声明窗口依赖，不能隐式启动窗口工厂，更不能留下该工厂的临时缓存。
        XCTAssertEqual(attempts, 0)
    }

    func testDeclaredDependencyRollsBackBeforeSendingAndCanRetry() async throws {
        var attempts = 0
        weak var child: StagedChild?
        let manager = ModoraManager(
            types: [ActionBoundaryRoutes.self],
            services: [
                ServiceFactory(StagedChild.self, scope: .scene) {
                    let value = StagedChild()
                    child = value
                    return value
                },
                ServiceFactory(ActionToken.self, scope: .transient) { resolver in
                    _ = try resolver.resolve(StagedChild.self)
                    attempts += 1
                    if attempts == 1 {
                        throw FactoryFailure.offline
                    }
                    return ActionToken()
                }
            ]
        )
        var sends = 0
        let request = DeclaredSend { _ in sends += 1 }
        do {
            try await manager.perform(request)
            XCTFail("依赖准备失败时不得执行操作")
        } catch ModoraError.routeFailed(_, let underlying) {
            XCTAssertTrue(underlying is FactoryFailure)
        }
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(sends, 0)
        XCTAssertNil(child)
        try await manager.perform(request)
        // 第二次准备成功后首次 resolve 必须复用预取值，不重复执行瞬时工厂。
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(sends, 1)
        XCTAssertNotNil(child)
    }
}
