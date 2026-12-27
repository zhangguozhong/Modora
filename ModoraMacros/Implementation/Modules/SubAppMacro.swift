import SwiftSyntax
import SwiftSyntaxMacros
import SwiftSyntaxBuilder

/// 对应 @SubApp。生成的调用由 Swift 类型检查器验证 SubApplication 约束。
public struct SubAppMacro: ModuleRegistrationMacro, ExtensionMacro {
    /// 子应用内旧式路由继续复用实例。与独立路由一样在同文件扩展内生成类型检查和工厂。
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard let method = try RouteCodeGenerator.routes(declaration, provider: false).first else {
            return []
        }
        return [try ExtensionDeclSyntax("extension \(type) { \(method) }")]
    }

    public static let registrarName = "modoraSubAppType"
}

/// 对应 @BizModule。与子应用复用展开逻辑，改由业务模块注册函数验证 BizModule 约束。
public struct BizModuleMacro: ModuleRegistrationMacro {
    public static let registrarName = "modoraBizType"
}

/// 两个业务宏共享 peer 和 member 角色，子应用另有路由扩展。编译器按角色请求展开，
/// 索引或重新编译时可能重复请求。各入口独立生成语法，不依赖调用顺序或共享可变状态。
public protocol ModuleRegistrationMacro: PeerMacro, MemberMacro {
    /// 注册函数的名称。宏将这个字符串写入调用表达式，由编译器解析目标函数。
    static var registrarName: String {
        get
    }
}

extension ModuleRegistrationMacro {
    /// 兼容成员入口。使用旧版 MemberMacro 接口的展开器在请求类型内部成员时调用。
    /// 为 @SubApp 或 @BizModule 补充 registrationName。当前展开器直接调用下方的
    /// conformingTo 重载，两个入口无需互相调用，否则可能重复生成同名成员。
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        try makeRegistrationMembers(declaration)
    }

    /// 当前成员入口。编译器处理 @attached(member) 时，请求生成类内部的 registrationName。
    /// protocols 指宏声明希望补充的协议遵循，不包含业务类已声明的全部协议。
    /// 这两个宏不添加协议遵循，因此只需读取类声明。这里不会写入 Mach-O 注册记录。
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        try makeRegistrationMembers(declaration)
    }

    /// 在编译期生成名称，展示列表时无需反射每个类型。名称不参与身份判断。
    private static func makeRegistrationMembers(
        _ declaration: some DeclGroupSyntax
    ) throws -> [DeclSyntax] {
        guard let type = declaration.as(ClassDeclSyntax.self) else {
            return []
        }
        var members: [DeclSyntax] = [
            """
            public nonisolated static var registrationName: String {
                \(literal: className(type))
            }
            """
        ]
        members += try InjectionCodeGenerator.injections(declaration)
        return members
    }

    /// 同级声明入口。编译器处理 @SubApp 或 @BizModule 的 @attached(peer) 时调用。
    /// 在类外生成私有注册项，函数名由具体宏提供。直接复用声明生成器，绕过 @Registered
    /// 的展开入口，确保生成的调用携带事件和启动能力。实际注册推迟到运行时扫描。
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        try ModoraRegistrationMacro.makeRegistrationDeclarations(
            declaration,
            functionName: registrarName,
            includesModuleCapabilities: true
        )
    }
}
