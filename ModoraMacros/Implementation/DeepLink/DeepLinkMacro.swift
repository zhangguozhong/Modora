import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct DeepLinkMacro: PeerMacro {
    /// 函数上的属性仅作为标记。结构体上的属性独立生成解析器，不依赖其他宏先展开。
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        if let method = declaration.as(FunctionDeclSyntax.self) {
            guard method.modifiers.contains(where: { $0.name.text == "static" }) else {
                throw RegistrationError("@DeepLink 的映射方法必须是 static")
            }
            return []
        }
        guard let item = declaration.as(StructDeclSyntax.self), item.genericParameterClause == nil
        else {
            throw RegistrationError("@DeepLink 需要非泛型结构体或提供者中的静态函数")
        }
        let name = item.name.text
        let members = item.memberBlock.members
        let initializers = members.compactMap { $0.decl.as(InitializerDeclSyntax.self) }
        var parameters: [LinkArgument] = []
        if let initializer = initializers.first {
            guard initializers.count == 1, initializer.optionalMark == nil,
                initializer.signature.effectSpecifiers == nil
            else {
                throw RegistrationError("多个、可失败或异步抛错初始化器请改用 @DeepLinkProvider")
            }
            parameters = try initializer.signature.parameterClause.parameters.map(LinkArgument.init)
        } else {
            for member in members {
                guard let variable = member.decl.as(VariableDeclSyntax.self),
                    !variable.modifiers.contains(where: { $0.name.text == "static" })
                else { continue }
                for binding in variable.bindings where binding.accessorBlock == nil {
                    if variable.bindingSpecifier.text == "let", binding.initializer != nil {
                        continue
                    }
                    guard
                        let key = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
                        let type = binding.typeAnnotation?.type
                    else {
                        throw RegistrationError("链接参数需要明确的属性名和类型")
                    }
                    parameters.append(try LinkArgument(key, type, binding.initializer?.value))
                }
            }
        }
        var generator = LinkGenerator(name: name)
        try generator.add(node, call: name, arguments: parameters)
        return try generator.emit()
    }
}

public struct DeepLinkProviderMacro: PeerMacro {
    /// 只扫描当前声明的原始成员，按真实参数标签生成直接调用，不运行任何业务初始化器。
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        let name: String
        let members: MemberBlockItemListSyntax
        if let type = declaration.as(EnumDeclSyntax.self), type.genericParameterClause == nil {
            name = type.name.text
            members = type.memberBlock.members
        } else if let type = declaration.as(StructDeclSyntax.self),
            type.genericParameterClause == nil
        {
            name = type.name.text
            members = type.memberBlock.members
        } else {
            throw RegistrationError("@DeepLinkProvider 需要非泛型 enum 或 struct")
        }
        var generator = LinkGenerator(name: name)
        for member in members {
            guard let method = member.decl.as(FunctionDeclSyntax.self) else { continue }
            for attribute in method.attributes {
                guard let link = attribute.as(AttributeSyntax.self),
                    link.attributeName.trimmedDescription.split(separator: ".").last == "DeepLink"
                else { continue }
                guard method.signature.effectSpecifiers?.asyncSpecifier == nil,
                    method.genericParameterClause == nil, method.signature.returnClause != nil,
                    method.modifiers.contains(where: { $0.name.text == "static" }),
                    !method.modifiers.contains(where: { $0.name.text == "private" })
                else {
                    throw RegistrationError("映射应为同文件可访问的同步 static 函数，返回具体路由")
                }
                let prefix = method.signature.effectSpecifiers == nil ? "" : "try "
                try generator.add(
                    link,
                    call: prefix + name + "." + method.name.text,
                    arguments: method.signature.parameterClause.parameters.map(LinkArgument.init)
                )
            }
        }
        return try generator.emit()
    }
}

private struct LinkArgument {
    let label: String
    let type: String
    let fallback: String?

    init(_ argument: FunctionParameterSyntax) throws {
        guard argument.firstName.text != "_", argument.ellipsis == nil else {
            throw RegistrationError("链接参数需要外部标签，不支持变长参数")
        }
        try self.init(argument.firstName.text, argument.type, argument.defaultValue?.value)
    }

    init(_ label: String, _ syntax: TypeSyntax, _ value: ExprSyntax?) throws {
        self.label = label
        let optional = syntax.as(OptionalTypeSyntax.self)?.wrappedType
        type = (optional ?? syntax).trimmedDescription
        if let value {
            // 只复制无副作用的字面量。默认表达式可能依赖声明作用域或调用位置。
            guard
                value.is(NilLiteralExprSyntax.self) || value.is(BooleanLiteralExprSyntax.self)
                    || value.is(IntegerLiteralExprSyntax.self)
                    || value.is(FloatLiteralExprSyntax.self)
                    || value.as(StringLiteralExprSyntax.self)?.segments.allSatisfy({
                        $0.is(StringSegmentSyntax.self)
                    }) == true
            else {
                throw RegistrationError("复杂默认值请在映射函数内处理")
            }
            fallback = value.trimmedDescription
        } else {
            fallback = optional == nil ? nil : "nil"
        }
    }
}

private struct LinkGenerator {
    let name: String
    var entries: [String] = []
    var patterns: [[String]] = []

    /// 只接受静态文字，使用转义后的 Swift 字符串生成代码，禁止插值改变声明含义。
    func literal(_ expr: ExprSyntax) throws -> String {
        guard let string = expr.as(StringLiteralExprSyntax.self), string.segments.count == 1,
            let segment = string.segments.first?.as(StringSegmentSyntax.self),
            !segment.content.text.isEmpty, !segment.content.text.contains("\\")
        else {
            throw RegistrationError("路径和别名需要非空静态字符串")
        }
        return segment.content.text
    }

    mutating func add(_ node: AttributeSyntax, call: String, arguments: [LinkArgument]) throws {
        guard case .argumentList(let values) = node.arguments else {
            throw RegistrationError("缺少映射路径")
        }
        var paths: [String] = []
        var aliases: [String: String] = [:]
        for argument in values {
            if argument.label?.text == "aliases" {
                guard let dictionary = argument.expression.as(DictionaryExprSyntax.self),
                    case .elements(let pairs) = dictionary.content
                else { throw RegistrationError("aliases 需要字典字面量") }
                for pair in pairs {
                    let key = try literal(pair.key)
                    guard aliases[key] == nil, arguments.contains(where: { $0.label == key }) else {
                        throw RegistrationError("重复或未知的别名字段 " + key)
                    }
                    aliases[key] = try literal(pair.value)
                }
            } else {
                paths.append(try literal(argument.expression))
            }
        }
        let keys = arguments.map { aliases[$0.label] ?? $0.label }
        guard !paths.isEmpty, Set(keys).count == keys.count else {
            throw RegistrationError("缺少路径或外部字段重名")
        }
        let args = zip(arguments, keys).map { arg, name -> String in
            let key = String(reflecting: name)
            let decode = "try parameters.decode(\(arg.type).self, forKey: \(key))"
            let value =
                arg.fallback.map { "parameters[\(key)] == nil ? \($0) : \(decode)" } ?? decode
            return arg.label + ": " + value
        }.joined(separator: ", ")
        for path in paths {
            let parts =
                path == "/"
                ? []
                : path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(
                    String.init
                )
            let names = parts.filter { $0.hasPrefix(":") }.map { String($0.dropFirst()) }
            guard path.hasPrefix("/"), !path.contains(where: { "?#%".contains($0) }),
                !parts.contains(where: { ["", ".", ".."].contains($0) }),
                Set(names).count == names.count, names.allSatisfy(keys.contains)
            else {
                throw RegistrationError("非法路径、重复占位符或缺少对应参数 " + path)
            }
            if patterns.contains(where: { p in
                p.count == parts.count
                    && zip(p, parts).allSatisfy {
                        $0 == $1 || $0.hasPrefix(":") || $1.hasPrefix(":")
                    }
            }) {
                throw RegistrationError("提供者内存在歧义路径 " + path)
            }
            patterns.append(parts)
            entries.append(
                "DeepLinkDescriptor(\(String(reflecting: path)), keys: \(String(reflecting: keys))) { parameters in \(call)(\(args)) }"
            )
        }
    }

    func emit() throws -> [DeclSyntax] {
        guard !entries.isEmpty else { throw RegistrationError("提供者需要至少一个 @DeepLink 静态方法") }
        let adapter = "__modoraLinks_" + name
        let group: DeclSyntax = """
            private final class \(raw: adapter): DeepLinkProviding {
                static var declaration: Any.Type { \(raw: name).self }
                @MainActor static var deepLinks: [DeepLinkDescriptor] {
                    [\(raw: entries.joined(separator: ", "))]
                }
            }
            """
        return [group]
            + ModoraRegistrationMacro.records(
                name: name,
                registeredName: adapter,
                functionName: "modoraDeepLinkType"
            )
    }
}
