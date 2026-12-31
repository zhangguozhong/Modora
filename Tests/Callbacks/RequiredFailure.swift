// 在独立进程触发必选属性失败，防止意外将底层错误内容打印到崩溃日志。
import Foundation
import ModoraService

private final class Credential {}
private struct FixtureError: LocalizedError {
    var errorDescription: String? { "private-diagnostic-sentinel" }
}

@MainActor
private final class Model {
    @Injected
    var credential: Credential
    @OptionalInjected
    var optional: Credential?
}

@main
struct RequiredFailure {
    @MainActor
    static func main() throws {
        let manager = ModoraManager(
            types: [],
            services: [
                ServiceFactory(Credential.self, scope: .application, make: { throw FixtureError() })
            ]
        )
        try manager.installApplicationServices()
        defer { manager.removeApplicationServices() }
        let model = Model()
        precondition(model.optional == nil)
        do {
            _ = try model.$credential.value()
            fatalError("unexpected success")
        } catch is FixtureError {}
        _ = model.credential
    }
}
