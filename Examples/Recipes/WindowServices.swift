import Modora

/// 每个场景的宿主在创建自己的管理器时注册这两个服务。
/// 生产项目可换成已有协议及工厂，账号数据使用会话作用域，避免跨账号复用。
struct WindowLabel {
    let text: String
}

struct AccountLabel {
    let text: String
}

@MainActor
final class WindowServices {
    // 窗口断开或会话切换后，旧对象不能继续使用原来的注入来源。
    @OptionalInjected
    private var window: WindowLabel?
    @LazyInjected(AccountLabel.self)
    private var account

    var windowTitle: String? { window?.text }

    func accountTitle() async throws -> String {
        let label = try await account.value
        try Task.checkCancellation()
        return label.text
    }

    /// 服务解析完成后，网络请求仍可能跨越注销、换窗或下一次刷新。
    /// 由业务在最后一次等待后同步核对窗口、账号代次和请求票据，通过才写入 UI。
    func loadProfile<Profile>(
        fetch: @MainActor (String) async throws -> Profile,
        isCurrent: @MainActor () -> Bool,
        apply: @MainActor (Profile) -> Void
    ) async throws {
        guard isCurrent() else { return }
        do {
            let account = try await accountTitle()
            guard isCurrent() else { return }
            let profile = try await fetch(account)
            try Task.checkCancellation()
            guard isCurrent() else { return }
            apply(profile)
        } catch {
            // 解析或加载失败也可能晚于换号。已取消的任务保留取消语义，
            // 过期请求安静结束，仍有效的错误由业务决定如何展示。
            try Task.checkCancellation()
            guard isCurrent() else { return }
            throw error
        }
    }

    /// 在真实窗口入口创建新模型。不要把其他窗口已经创建好的模型传进闭包。
    static func create(in modora: ModoraManager) throws -> WindowServices {
        try modora.withServiceScope { WindowServices() }
    }
}
