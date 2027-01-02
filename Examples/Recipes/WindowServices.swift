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

    /// 在真实窗口入口创建新模型。不要把其他窗口已经创建好的模型传进闭包。
    static func create(in modora: ModoraManager) throws -> WindowServices {
        try modora.withServiceScope { WindowServices() }
    }
}
