import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct RouteMacro: PeerMacro {
    /// 编译器处理方法特性时只校验位置类型，不在同级重复生成路由。
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        guard declaration.is(FunctionDeclSyntax.self) else {
            throw RegistrationError("@Route 只能标记路由构建方法")
        }
        return []
    }
}
