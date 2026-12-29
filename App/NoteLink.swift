import ModoraDeepLink

/// 外部协议与内部 NoteDraft 分开声明。路径参数和查询参数复用同一构造方法。
@DeepLinkProvider
enum NoteLinks {
    @DeepLink("/draft/:title", "/draft")
    static func draft(title: String) -> NoteDraft {
        NoteDraft(title: title)
    }
}
