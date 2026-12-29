import SwiftSyntax
import SwiftSyntaxMacros
import SwiftSyntaxBuilder

struct RegistrationError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) {
        description = message
    }
}

// Swift 5.9 自带的 SwiftSyntax 和 509 版本的修饰符类型有差异。
// 遍历共有的词法标记，避免依赖特定版本的修饰符列表接口。
private func isFinal<S: SyntaxProtocol>(_ list: S?) -> Bool {
    list?.tokens(viewMode: .sourceAccurate).contains {
        $0.tokenKind == .keyword(.final)
    } == true
}

// 取 class 关键字后的标识符，兼容新旧版本的类名访问接口。
func className(_ type: ClassDeclSyntax) -> String {
    type.classKeyword.nextToken(viewMode: .sourceAccurate)?.text ?? ""
}

/// 为普通类生成同文件的私有注册声明，因此私有业务类也能参与发现。
public struct ModoraRegistrationMacro: PeerMacro {
    /// 编译器展开 @Registered 的 @attached(peer) 时调用，在原类旁生成私有注册项。
    /// 普通类型仅需返回元类型，不生成 registrationName，也不请求业务模块能力。
    /// @SubApp 和 @BizModule 由各自的 peer 入口直接调用下方的共享生成器。
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        try makeRegistrationDeclarations(declaration, functionName: "modoraRegisteredType")
    }

    /// 三种宏共用同一套声明校验和注册格式。这里只生成 Swift 语法，插件不会调用业务代码。
    /// - Parameters:
    ///   - declaration: 宏所附着的原始类型声明。
    ///   - functionName: 插件指定的注册函数标识符，插入源码后由编译器解析并检查泛型约束。
    ///   - includesModuleCapabilities: 业务宏额外生成事件与启动能力参数，普通类只传元类型。
    /// - Returns: 供编译器放在原声明旁的专用段记录或兼容注册类。
    static func makeRegistrationDeclarations(
        _ declaration: some DeclSyntaxProtocol,
        functionName: String,
        includesModuleCapabilities: Bool = false
    ) throws -> [DeclSyntax] {
        guard let type = declaration.as(ClassDeclSyntax.self), type.genericParameterClause == nil
        else {
            throw RegistrationError("自动注册只支持非泛型顶层类")
        }
        guard isFinal(type.modifiers) else {
            throw RegistrationError("注册类型必须为 final class")
        }
        return records(
            name: className(type),
            functionName: functionName,
            includesModuleCapabilities: includesModuleCapabilities
        )
    }

    static func records(
        name: String,
        registeredName: String? = nil,
        functionName: String,
        includesModuleCapabilities: Bool = false
    ) -> [DeclSyntax] {
        // 在具体类型可见的调用点完成泛型重载选择。两条 Mach-O 路径共用同一份能力信息。
        let capabilityArguments =
            includesModuleCapabilities
            ? ", event: modoraEventCapability(\(name).self), launch: modoraLaunchCapability(\(name).self)"
            : ""
        // 专用段路径在扫描器调用无捕获闭包时执行注册函数。兼容路径在读取
        // registeredType 计算属性时执行同一个调用。两者都只传递元类型，不构造业务实例。
        #if compiler(>=6.3) && !MODORA_TEST_OBJC && !MODORA_TEST_CLASSLIST
        return [
            """
            // 链接裁剪时保留未被显式引用的记录。标记为 MODORA 加协议版本 1。
            // 记录的第二个字段是无捕获的 C 函数指针，读取端必须同步校验格式。
            @used @section("__DATA,__modora_v1")
            private let __modoraEntry_\(raw: name): ModoraRegistrationRecord = (0x4D4F444F52410001, {
                \(raw: functionName)(\(raw: registeredName ?? name).self\(raw: capabilityArguments))
            })
            """
        ]
        #else
        return [
            """
            // 旧编译器让链接器把私有注册类放入类表。业务类本身无需继承 NSObject。
            private final class __modoraEntry_\(raw: name): ModoraRegistrationAnchor {
                override class var registeredType: AnyClass? {
                    \(raw: functionName)(\(raw: registeredName ?? name).self\(raw: capabilityArguments))
                }
            }
            """
        ]
        #endif
    }
}
