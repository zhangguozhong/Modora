// 只导入模块能力。场景连接触发预热，无需宿主手动调用注册或创建业务实例。
import ModoraModule
import Foundation

/// 业务模块只订阅愿意处理的事件，无需在宿主登记类名。
/// 仅演示内存中的统计计数，不保存 URL、设备标识或其他个人数据。
@BizModule
final class ActivityModule: BizModule, URLHandling, SceneLifecycle, MemoryPressureHandling {
    static var launchPolicy: ModuleLaunchPolicy {
        .sceneConnection
    }
    private(set) var activations = 0
    private(set) var receivedLinks = 0
    static func accepts(_ event: SystemEvent) -> Bool {
        guard case let .url(url) = event else {
            return false
        }
        return url.isFileURL
    }

    func handleSystemEvent(_ event: SystemEvent) async throws -> EventResult {
        receivedLinks += 1
        return .handled
    }

    func sceneDidBecomeActive() {
        activations += 1
    }

    func didReceiveMemoryWarning() {
        receivedLinks = 0
    }
}
