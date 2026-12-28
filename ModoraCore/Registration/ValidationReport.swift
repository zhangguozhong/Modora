/// 仅反映当前注册目录的已知问题。动态工厂在实际使用时检查，不为预检实例化业务对象。
public struct ValidationReport {
    public let issues: [ModoraError]
    public var isValid: Bool { issues.isEmpty }
}

public extension ModoraManager {
    func validate() -> ValidationReport { ValidationReport(issues: configurationIssues) }
    func validateOrThrow() throws {
        if let first = configurationIssues.first { throw first }
    }
}
