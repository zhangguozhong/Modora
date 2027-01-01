import ModoraDeepLink

/// 外部协议与内部 NoteDraft 分开声明。路径参数和查询参数复用同一构造方法。
@DeepLinkProvider
enum NoteLinks {
    @DeepLink("/draft/:title", "/draft")
    static func draft(title: String) -> NoteDraft {
        NoteDraft(title: title)
    }
}

/// 分享只允许导出草稿标题。回调和本地页面记录不会进入链接，斜线也可由查询字段安全携带。
extension NoteDraft: DeepLinkExportable {
    static var canonicalPath: String { "/draft" }
    var linkParameters: [String: String] { ["title": title] }
}
