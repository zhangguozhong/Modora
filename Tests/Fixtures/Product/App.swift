import ModoraDeepLink
import ModoraRegistry
import ModoraService

/// 由运行时先确认夹具真正触发目标错误，再将同一链接产物的注册清单提供给 audit。
@main
struct Host {
    @MainActor
    static func main() throws {
        let snapshot = ModoraTypeRegistry.snapshot
        precondition(snapshot.issues.isEmpty)
        print(snapshot.registrationNames.joined(separator: "\n"))
        let manager = ModoraManager()
        #if OWNER
        precondition(manager.configurationIssues.isEmpty)
        #elseif UNBOUND
        precondition(
            manager.configurationIssues.contains {
                if case .moduleNotFound = $0 { return true }
                return false
            }
        )
        #elseif ROUTE
        precondition(
            manager.configurationIssues.contains {
                if case .duplicateRoute = $0 { return true }
                return false
            }
        )
        #elseif LINK || LEGACY
        do {
            _ = try DeepLinkResolver(origins: ["https://example.org"])
            fatalError("未拒绝歧义模板")
        } catch DeepLinkError.ambiguousPattern {}
        #elseif CYCLE || LIFETIME || MISSING
        do {
            try manager.validateServiceGraph()
            fatalError("未拒绝非法服务图")
        } catch {
            #if CYCLE
            guard case ModoraError.circularDependency = error else { throw error }
            #elseif MISSING
            guard case ModoraError.missingService = error else { throw error }
            #else
            guard case ModoraError.lifetimeMismatch = error else { throw error }
            #endif
        }
        #else
        try manager.validateServiceGraph()
        #endif
    }
}
