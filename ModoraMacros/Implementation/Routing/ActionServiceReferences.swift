import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

/// 只识别本方法 RouteContext 的直接类型请求。局部闭包及条件编译中的符号可能在注册点不可见，
/// 此类动态依赖通过 ActionRoute.requiredServices 声明，避免宿主插件猜测目标平台。
final class ActionServiceReferences: SyntaxVisitor {
    let contextName: String
    var types: [String] = []

    init(contextName: String) {
        self.contextName = contextName
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: IfConfigDeclSyntax) -> SyntaxVisitorContinueKind {
        .skipChildren
    }
    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        .skipChildren
    }
    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        .skipChildren
    }

    override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        #if compiler(<5.10)
        let argument = call.argumentList.first?.expression
        #else
        let argument = call.arguments.first?.expression
        #endif
        guard call.calledExpression.trimmedDescription == contextName + ".resolve",
            let expression = argument?.as(MemberAccessExprSyntax.self),
            expression.trimmedDescription.hasSuffix(".self")
        else {
            return .visitChildren
        }
        let type = expression.trimmedDescription
        if !types.contains(type) {
            types.append(type)
        }
        return .skipChildren
    }
}
