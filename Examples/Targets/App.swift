import Caller
import Contracts
import ModoraRegistry
import ModoraService

/// 主程序最终链接 Provider，无需 import 具体实现。标准输出只写当前产物实际发现的注册身份。
@main
struct Host {
    @MainActor
    static func main() async throws {
        let snapshot = ModoraTypeRegistry.snapshot
        precondition(snapshot.issues.isEmpty)
        print(snapshot.registrationNames.joined(separator: "\n"))
        // 检查漏链时只导出实际身份，不能在确认注册完整前强制读取必选服务。
        if CommandLine.arguments.contains("--manifest") { return }
        let manager = ModoraManager()
        let profile = try manager.withServiceScope { Profile() }
        let login = try await profile.deferred.value
        precondition(profile.login === login && profile.avatar == nil)
    }
}
