import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct RouteProviderMacro: MemberMacro, ExtensionMacro, PeerMacro, MemberAttributeMacro {
    /// 路由工厂一定在主执行器构建页面，方法体可安全调用 UIKit 和页面上下文。
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingAttributesFor member: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AttributeSyntax] {
        guard let function = member.as(FunctionDeclSyntax.self) else {
            return []
        }
        let names = function.attributes.compactMap {
            $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription.split(separator: ".").last
        }
        return names.contains("Route") && !names.contains("MainActor") ? ["@MainActor"] : []
    }

    /// 成员展开阶段只生成路由组的归属元数据，构建工厂由扩展入口生成。
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        try expansion(of: node, providingMembersOf: declaration, in: context)
    }

    /// SwiftSyntax 509 的成员入口。新旧编译器共用同一份语法生成器。
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        var owner = "nil"
        if case .argumentList(let args) = node.arguments, let first = args.first {
            owner = first.expression.trimmedDescription
        }
        return [
            """
            @MainActor public static var modoraOwner: (any ApplicationEntry.Type)? {
                \(raw: owner)
            }
            """
        ]
    }

    /// 扩展展开阶段生成工厂与协议遵循。工厂放在同文件扩展内仍可访问 private 方法，
    /// 同时让编译器对每条返回值直接报错，避免成员宏体中的错误延迟到生成 SIL 时暴露。
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        let methods = try RouteCodeGenerator.routes(declaration, provider: true)
        guard let method = methods.first else {
            return []
        }
        return [try ExtensionDeclSyntax("extension \(type): RouteProviding { \(method) }")]
    }

    /// 同级展开阶段复用既有专用段和旧编译器类表生成器。
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        let name: String
        if let group = declaration.as(EnumDeclSyntax.self), group.genericParameterClause == nil {
            name = group.name.text
        } else if let group = declaration.as(StructDeclSyntax.self),
            group.genericParameterClause == nil
        {
            name = group.name.text
        } else {
            throw RegistrationError("@RouteProvider 需要非泛型顶层 enum 或 struct")
        }
        return ModoraRegistrationMacro.records(
            name: name,
            functionName: "modoraRouteType"
        )
    }
}
