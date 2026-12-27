import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

/// 从声明生成路由表。只输出编译期可校验的直接调用，不在运行时反射方法。
enum RouteCodeGenerator {
    /// @Route 自身只标记方法。外层宏收集所有方法，按真实参数标签生成直接调用。
    /// 路由组只生成一个注册项，成员方法不会额外增加 Mach-O 记录。
    static func routes(_ declaration: some DeclGroupSyntax, provider: Bool) throws -> [DeclSyntax] {
        let expressions = try routeExpressions(
            declaration.memberBlock.members,
            provider: provider,
            requiresStatic: declaration.is(EnumDeclSyntax.self)
        )
        if expressions.isEmpty {
            if provider {
                throw RegistrationError("@RouteProvider 至少需要一个 @Route 方法")
            }
            return []
        }
        let head =
            provider
            ? "func modoraDestinations(for owner: any ApplicationModule.Type) ->"
            : "var modoraRoutes:"
        let body: String
        if expressions.contains(where: {
            $0.hasPrefix("#")
        }) {
            body =
                "var entries: [ModuleDestination] = []\n" + statements(expressions)
                + "\nreturn entries"
        } else {
            // 常见无条件路由仍直接生成数组字面量，不增加逐条追加的成本。
            body = "return [" + expressions.joined(separator: ",\n") + "]"
        }
        return [
            """
            @MainActor public static \(raw: head) [ModuleDestination] {
                \(raw: body)
            }
            """
        ]
    }

    private static func statements(_ expressions: [String]) -> String {
        expressions.map {
            $0.hasPrefix("#") ? $0 : "entries.append(\($0))"
        }.joined(separator: "\n")
    }

    /// 插件在 macOS 上运行，不能根据插件自身的平台来判断目标的 #if。
    /// 将原始分支结构写入生成的工厂，交给目标编译器选择，保留空分支和嵌套条件。
    private static func routeExpressions(
        _ members: MemberBlockItemListSyntax,
        provider: Bool,
        requiresStatic: Bool
    ) throws -> [String] {
        var expressions: [String] = []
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
                    if let nested = clause.elements?.as(MemberBlockItemListSyntax.self) {
                        let branch = try routeExpressions(
                            nested,
                            provider: provider,
                            requiresStatic: requiresStatic
                        )
                        if !branch.isEmpty {
                            lines.append(statements(branch))
                            found = true
                        }
                    }
                }
                if found {
                    lines.append("#endif")
                    expressions.append(lines.joined(separator: "\n"))
                }
                continue
            }
            guard let function = member.decl.as(FunctionDeclSyntax.self),
                function.attributes.contains(where: {
                    $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription.split(
                        separator: "."
                    ).last == "Route"
                })
            else {
                continue
            }
            let parameters = function.signature.parameterClause.parameters
            let isStatic = function.modifiers.contains {
                $0.name.text == "static"
            }
            guard let request = parameters.first, provider || !isStatic,
                !requiresStatic || isStatic,
                function.signature.effectSpecifiers?.asyncSpecifier == nil,
                function.genericParameterClause == nil,
                !function.modifiers.contains(where: {
                    ["class", "mutating"].contains($0.name.text)
                })
            else {
                throw RegistrationError("@Route 需要同步方法和具体请求参数，enum 必须使用 static，子应用使用实例方法")
            }
            var arguments: [String] = []
            var contextName: String?
            for (index, parameter) in parameters.enumerated() {
                let label = parameter.firstName.text
                let value: String
                if index == 0 {
                    value = "request"
                } else {
                    switch parameter.type.trimmedDescription.split(separator: ".").last {
                    case "RouteContext":
                        contextName = (parameter.secondName ?? parameter.firstName).text
                        value = "context"
                    case "ModuleRouter": value = "context.router"
                    default: throw RegistrationError("@Route 附加参数只支持 RouteContext 或 ModuleRouter")
                    }
                }
                arguments.append((label == "_" ? "" : label + ": ") + value)
            }
            let owner = provider ? "owner" : "Self.self"
            // 静态工厂不构造提供者。原有 struct 实例方法和子应用实例方法仍走原路径。
            let receiver =
                provider ? (isStatic ? "Self" : "Self()") : "context.application(Self.self)"
            let canThrow = function.signature.effectSpecifiers != nil || !provider
            let call =
                (canThrow ? "try " : "") + receiver + "." + function.name.text
                + "(" + arguments.joined(separator: ", ") + ")"
            var dependencies = ""
            if let contextName, let body = function.body,
                ["Void", "()", "Swift.Void"].contains(
                    function.signature.returnClause?.type.trimmedDescription ?? "Void"
                )
            {
                let visitor = ActionServiceReferences(contextName: contextName)
                visitor.walk(body)
                if !visitor.types.isEmpty {
                    dependencies = ", dependencies: [" + visitor.types.joined(separator: ", ") + "]"
                }
            }
            // 仅静态提供者或独立结构体可以省略上下文。子应用实例必须通过上下文取得。
            let direct = provider && parameters.count == 1
            let prefix = direct ? "contextFree: " : ""
            let argumentsList = direct ? "request" : "request, context"
            expressions.append(
                """
                ModuleDestination(\(prefix)\(request.type.trimmedDescription).self, owner: \(owner)\(dependencies)) { \(argumentsList) in
                    let validate = ModuleDestination.resultCheck(for: \(request.type.trimmedDescription).self)
                    return validate(\(call))
                }
                """
            )
        }
        return expressions
    }
}
