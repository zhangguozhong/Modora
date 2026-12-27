import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

/// 注册与构造严格分开。扫描阶段只返回类型，服务实例由窗口第一次解析时创建。
public struct ServiceMacro: PeerMacro, ExtensionMacro {
    /// 同级展开沿用现有注册后端，旧编译器使用类表锚点，新编译器写专用段。
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        try ModoraRegistrationMacro.makeRegistrationDeclarations(
            declaration,
            functionName: "modoraServiceType"
        )
    }

    /// 扩展展开生成强类型工厂。契约不匹配、缺少无参构造器时由编译器直接诊断。
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        // 附加宏参数若引用被修饰类型本身，编译器会在推导扩展遵循时递归展开。
        // 省略契约时直接生成类元类型，调用侧无需再次写出自己的类名。
        var contract = type.trimmedDescription + ".self"
        var scope = ".session"
        if case .argumentList(let args) = node.arguments {
            for argument in args {
                if argument.label?.text == "scope" {
                    scope = argument.expression.trimmedDescription
                } else if argument.expression.trimmedDescription != "nil" {
                    contract = argument.expression.trimmedDescription
                }
            }
        }
        return [
            try ExtensionDeclSyntax(
                """
                extension \(type): ServiceProviding {
                    @MainActor public static var modoraFactory: ServiceFactory {
                        ServiceFactory(\(raw: contract), scope: \(raw: scope)) {
                            Self.init()
                        }
                    }
                }
                """
            )
        ]
    }
}
