import Foundation
import Modora

/// 一个窗口一份。适合无法取消的 SDK 回调，例如用户资料加载。
/// 每次刷新签发新标识，旧请求即使在账号切回原用户后才返回也不能写入新状态。
@MainActor
final class SessionUpdates<Value> {
    private var signedOut = false
    private var latest: UUID?
    private(set) var value: Value?

    func refresh(_ load: (@escaping @MainActor (Value) -> Void) -> Void) {
        guard !signedOut else { return }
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

    /// 仅由账号管理器确认注销后调用。传入同一账号的窗口快照，每个管理器一次。
    /// 再次核对登录代次，防止旧账号的注销请求清掉新会话。
    static func signOut(
        windows: [(updates: SessionUpdates<Value>, manager: ModoraManager)],
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async {
        // 已授权的账号管理器在主执行器上直接调用。首次挂起前同步封停所有窗口，
        // 避免排队中的 SDK 回调在等待独立任务期间写回。过期的注销不能封停新模型。
        guard isCurrent() else { return }
        for (updates, _) in windows {
            updates.signedOut = true
            updates.invalidate()
        }
        // 账号注销属于应用级操作。普通 Task 会继承页面权限，可能无权清理其他窗口。
        // 仅在已授权的注销入口脱离页面任务，普通导航不得用它绕过来源校验。
        await Task.detached {
            await resetWindows(windows, isCurrent: isCurrent)
        }.value
    }

    private static func resetWindows(
        _ windows: [(updates: SessionUpdates<Value>, manager: ModoraManager)],
        isCurrent: @MainActor () -> Bool
    ) async {
        // 独立任务重新进入主执行器时，先确认窗口仍属于发起注销的那次登录。
        guard isCurrent() else { return }
        for (_, manager) in windows { manager.resetSession() }
        // 等待空闲不是重置回执。新登录由账号管理器串行安排，并新建模型。
        for (_, manager) in windows { await manager.waitUntilIdle() }
    }
}
