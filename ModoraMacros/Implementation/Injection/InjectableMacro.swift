import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

/// 仅保留旧源码的协议遵循。不会枚举字段或生成成员访问。
public struct InjectableMacro: MemberMacro, ExtensionMacro {
    /// 保留旧声明的成员角色，保证已发布宏的签名不变。无需检查属性，始终返回空列表。
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        []
    }

    /// 新版编译器会传入待补齐的协议列表。协议由扩展角色处理，成员角色仍为空。
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        []
    }

    /// 只生成类型遵循，不创建注册记录。页面和模型的有效期由使用它们的窗口决定。
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        [try ExtensionDeclSyntax("extension \(type): ServiceInjectable {}")]
    }
}
