import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros

/// 在 Mac 上直接调用宏实现，覆盖当前编译器通常不会主动请求的旧版成员入口。
/// 业务调用点的类型检查和真实 Mach-O 记录读取由集成测试另行验证。
@main
struct MacroExpansionChecks {
    static func main() throws {
        let declaration: DeclSyntax = "final class Sample {}"
        let type = declaration.as(ClassDeclSyntax.self)!
        let attribute: AttributeSyntax = "@Registered"
        let peers = try ModoraRegistrationMacro.expansion(
            of: attribute,
            providingPeersOf: type,
            in: BasicMacroExpansionContext()
        )
        let source = try checkPeer(peers, function: "modoraRegisteredType")
        precondition(
            !source.contains("modoraEventCapability") && !source.contains("modoraLaunchCapability")
        )
        try checkModule(SubAppMacro.self, "@SubApp", type, function: "modoraSubAppType")
        try checkModule(BizModuleMacro.self, "@BizModule", type, function: "modoraBizType")
    }

    private static func checkModule<M: MemberMacro & PeerMacro>(
        _ macro: M.Type,
        _ attribute: AttributeSyntax,
        _ type: ClassDeclSyntax,
        function: String
    ) throws {
        // 两个入口独立执行，避免新版接口的默认转发掩盖旧入口没有实现的问题。
        let legacy = try macro.expansion(
            of: attribute,
            providingMembersOf: type,
            in: BasicMacroExpansionContext()
        )
        let current = try macro.expansion(
            of: attribute,
            providingMembersOf: type,
            conformingTo: [],
            in: BasicMacroExpansionContext()
        )
        precondition(legacy.count == 1 && current.count == 1)
        let member = current[0].description
        precondition(legacy[0].description == member && !current[0].hasError)
        precondition(member.contains("registrationName") && member.contains("\"Sample\""))
        print(member)
        let peers = try macro.expansion(
            of: attribute,
            providingPeersOf: type,
            in: BasicMacroExpansionContext()
        )
        let source = try checkPeer(peers, function: function)
        precondition(source.contains("modoraEventCapability(Sample.self)"))
        precondition(source.contains("modoraLaunchCapability(Sample.self)"))
    }

    private static func checkPeer(_ peers: [DeclSyntax], function: String) throws -> String {
        precondition(peers.count == 1 && !peers[0].hasError)
        let source = peers[0].description
        precondition(
            source.contains("__modoraEntry_Sample") && source.contains("\(function)(Sample.self")
        )
        #if compiler(>=6.3) && !MODORA_TEST_CLASSLIST && !MODORA_TEST_OBJC
        precondition(source.contains("__modora_v1"))
        #else
        precondition(source.contains("ModoraRegistrationAnchor"))
        #endif
        print(source)
        return source
    }
}
