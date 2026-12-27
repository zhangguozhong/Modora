import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

/// 只读取当前声明的语法节点，不扫描目录、不依赖其他宏的展开顺序。
/// 编译器负责校验请求协议、服务类型、参数标签和返回类型。
enum InjectionCodeGenerator {
    static func injections(
        _ declaration: some DeclGroupSyntax,
        required: Bool = false
    ) throws -> [DeclSyntax] {
        let statements = try bindings(declaration.memberBlock.members)
        guard required || !statements.isEmpty else {
            return []
        }
        return [
            """
            @MainActor public func modoraInject(_ context: InjectionContext) throws {
                \(raw: statements.joined(separator: "\n"))
            }
            """
        ]
    }

    /// 业务可以按功能包或目标平台控制注入属性。保留完整的条件链（包括空分支），
    /// 由消费端的编译环境选择实际需要的绑定，不能用运行宏的 Mac 环境推断。
    private static func bindings(_ members: MemberBlockItemListSyntax) throws -> [String] {
        var statements: [String] = []
        for member in members {
            if let conditional = member.decl.as(IfConfigDeclSyntax.self) {
                var lines: [String] = []
                var found = false
                for clause in conditional.clauses {
                    lines.append(
                        clause.poundKeyword.text
                            + (clause.condition.map {
                                " " + $0.trimmedDescription
                            } ?? "")
                    )
                    if let children = clause.elements?.as(MemberBlockItemListSyntax.self) {
                        let nested = try bindings(children)
                        found = found || !nested.isEmpty
                        lines.append(contentsOf: nested)
                    }
                }
                if found {
                    lines.append("#endif")
                    statements.append(contentsOf: lines)
                }
                continue
            }
            guard let property = member.decl.as(VariableDeclSyntax.self),
                property.attributes.contains(where: {
                    guard
                        let name = $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription
                            .split(separator: ".").last
                    else {
                        return false
                    }
                    return ["Injected", "OptionalInjected", "LazyInjected"].contains(String(name))
                })
            else {
                continue
            }
            guard property.bindings.count == 1,
                let name = property.bindings.first?.pattern.as(IdentifierPatternSyntax.self)?
                    .identifier.text,
                !property.modifiers.contains(where: {
                    $0.name.text == "static"
                })
            else {
                throw RegistrationError("注入属性必须单独声明为实例属性")
            }
            statements.append("try self._\(name).bind(to: context)")
        }
        return statements
    }
}
