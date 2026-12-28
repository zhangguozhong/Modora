import ModoraDeepLink

/// 外部协议与内部 NoteDraft 分开声明。仅映射宿主主动开放的笔记入口。
@Registered
final class NoteLink: DeepLinkMapping {
    static let pattern = "/draft/:title"
    static func route(_ parameters: DeepLinkParameters) throws -> any ModuleRoute {
        NoteDraft(title: try parameters.value("title"))
    }
}
