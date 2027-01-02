import Foundation
import Modora

/// 一个窗口一份。适合无法取消的 SDK 回调，例如用户资料加载。
/// 每次刷新签发新标识，旧请求即使在账号切回原用户后才返回也不能写入新状态。
@MainActor
final class SessionUpdates<Value> {
    private var latest: UUID?
    private(set) var value: Value?

    func refresh(_ load: (@escaping @MainActor (Value) -> Void) -> Void) {
        let ticket = UUID()
        latest = ticket
        load { [weak self] result in
            guard let self, self.latest == ticket else { return }
            // 这里只接收一次结果，持续订阅应保存 SDK 的退订句柄并在退出时关闭。
            self.latest = nil
            self.value = result
        }
    }

    /// 在离开页面或断开窗口时也能独立使用，无需注销整个账号。
    func invalidate() {
        latest = nil
        value = nil
    }

    /// 由窗口的会话协调者串行调用。先撤销业务回调，再清理该窗口的 Modora 会话。
    /// 应用级服务仍然存在，业务方需另行清除凭据和账号缓存。
    func signOut(in modora: ModoraManager) async {
        invalidate()
        modora.resetSession()
        await modora.waitUntilIdle()
    }
}
