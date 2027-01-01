import CryptoKit
import Foundation
import SwiftParser
import SwiftSyntax

// 只分析源文件中可以直接识别的声明和服务请求。扩展、别名等动态关系仍由容器校验。
// SwiftSyntax 新旧版本访问成员和参数的接口不同，分支只影响语法读取。
private let registrationMarkers: Set<String> = [
    "SubApp", "BizModule", "Registered", "RouteProvider", "Service", "DeepLink", "DeepLinkProvider"
]

// 语法工具没有链接器的类型信息，只认当前输入中唯一、显式的构造签名。
// 不能证明的边进入报告；不要调用工厂，也不要把空依赖表当作验证成功。
var constructors = [String: [[String]]]()
var aliases = [String: [String]]()
var unverified = Set<String>()
// 只有提供方未知才可能补齐其他位置缺失的服务。动态路径、未知消费边及作用域
// 仍会让严格检查返回未完成，但不能据此放过已经可以证明的服务缺失。
var hasUnknownServiceProviders = false
func unresolved(_ reason: String, mayProvideServices: Bool) {
    unverified.insert(reason)
    if mayProvideServices { hasUnknownServiceProviders = true }
}
// 统一入口重新导出 Service，两个限定名均为公开用法。
let injectionModules: Set<String> = ["ModoraService", "Modora"]
var externalDependencies = Set<String>()

func contractName(_ spelling: String) -> String {
    var name = spelling.trimmingCharacters(in: .whitespacesAndNewlines)
    var seen = Set<String>()
    while seen.insert(name).inserted {
        if name.hasPrefix("(any "), name.hasSuffix(")") {
            name = String(name.dropFirst().dropLast())
        }
        if name.hasPrefix("any ") { name.removeFirst(4) }
        if let module = environment["MODORA_GRAPH_MODULE"], name.hasPrefix(module + ".") {
            name.removeFirst(module.count + 1)
        }
        guard let choices = aliases[name], choices.count == 1 else { break }
        name = choices[0]
    }
    return name
}

func explicitParameters(_ expression: ExprSyntax) -> [String]? {
    if let closure = expression.as(ClosureExprSyntax.self) {
        guard let signature = closure.signature,
            case .parameterClause(let clause) = signature.parameterClause
        else { return nil }
        let names = clause.parameters.compactMap { $0.type?.trimmedDescription }
        return names.count == clause.parameters.count ? names : nil
    }
    guard let base = expression.as(MemberAccessExprSyntax.self)?.base,
        expression.trimmedDescription.hasSuffix(".init"),
        let choices = constructors[contractName(base.trimmedDescription)], choices.count == 1
    else { return nil }
    return choices[0]
}

/// 仅接受静态数组、单表达式 getter 或单条 return。运行时分支、拼接和外部列表
/// 都不能保证某个元素会出现在实际注册结果中，不能遍历所有分支后取并集。
func declaredArray(_ binding: PatternBindingSyntax) -> ArrayExprSyntax? {
    if let initial = binding.initializer { return initial.value.as(ArrayExprSyntax.self) }
    guard let block = binding.accessorBlock,
        case .getter(let body) = block.accessors, body.count == 1,
        let item = body.first?.item
    else { return nil }
    return item.as(ArrayExprSyntax.self)
        ?? item.as(ReturnStmtSyntax.self)?.expression?.as(ArrayExprSyntax.self)
}

final class Uses: SyntaxVisitor {
    // 只导出可以证明的强构造边。普通注入属性、运行时 resolve 调用不等同于构造参数。
    var typed = Set<String>()
    var positions = [String: AbsolutePosition]()
    var services: [String] = []
    var routes: [String] = []
    var factories: [String] = []
    var dependencies: [String] = []
    var section = ""
    var scopes: [String: String] = [:]
    var factoryRequests: [String: [String]] = [:]
    override func visit(_ expr: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        #if compiler(<5.10)
        let member = expr.name.text
        #else
        let member = expr.declName.baseName.text
        #endif
        if section == "provides", member == "self", let base = expr.base {
            services.append(contractName(base.trimmedDescription))
        }
        return .visitChildren
    }

    override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        #if compiler(<5.10)
        let argument = call.argumentList.first?.expression.as(MemberAccessExprSyntax.self)
        let member = argument?.name.text
        #else
        let argument = call.arguments.first?.expression.as(MemberAccessExprSyntax.self)
        let member = argument?.declName.baseName.text
        #endif
        guard member == "self", let rawKey = argument?.base?.trimmedDescription else {
            if section == "factories" {
                unresolved("dynamic factory list", mayProvideServices: true)
            }
            return .visitChildren
        }
        let key = contractName(rawKey)
        let name = call.calledExpression.trimmedDescription.split(separator: ".").last
        switch (section, name) {
        case ("inject", "resolve"), ("build", "resolve"): dependencies.append(key)
        case ("factories", "init"), ("factories", "ServiceFactory"), ("factories", "typed"):
            if name == "typed",
                ![".typed", "ServiceFactory.typed", "ModoraService.ServiceFactory.typed"].contains(
                    call.calledExpression.trimmedDescription
                )
            {
                unresolved("factory: " + key, mayProvideServices: true)
                return .skipChildren
            }
            positions[key] = call.positionAfterSkippingLeadingTrivia
            factories.append(key)
            #if compiler(>=5.10)
            let arguments = call.arguments
            #else
            let arguments = call.argumentList
            #endif
            if let scope = arguments.first(where: { $0.label?.text == "scope" })?.expression.as(
                MemberAccessExprSyntax.self
            ) {
                scopes[key] = String(scope.trimmedDescription.split(separator: ".").last ?? "")
            }
            if name == "typed" {
                let constructor =
                    arguments.first(where: { $0.label?.text == "constructor" })?.expression
                    ?? call.trailingClosure.map { ExprSyntax($0) }
                if let constructor, let parameters = explicitParameters(constructor) {
                    typed.insert(key)
                    factoryRequests[key] = parameters.map(contractName)
                } else {
                    unverified.insert("constructor: " + key)
                }
                return .skipChildren
            }
            unverified.insert("dynamic factory: " + key)
            // 解析直接写出的构造依赖，不对不透明辅助函数或捕获的外部对象作推断。
            let nested = Uses(viewMode: .sourceAccurate)
            nested.section = "build"
            nested.walk(call)
            factoryRequests[key] = nested.dependencies
            return .skipChildren
        case ("destinations", "init"), ("destinations", "ModuleDestination"):
            positions[key] = call.positionAfterSkippingLeadingTrivia
            routes.append(key)
        default: break
        }
        return .visitChildren
    }
}

// 保留编译条件的嵌套结构，由目标编译器求值，避免按宿主平台猜测 os、arch 和 canImport。
// 探针只包含条件指令和占位结构体，不编译或执行业务源文件。
final class Branches: SyntaxVisitor {
    var probe = ""
    var spans: [(Int, Int, Int)] = []
    override func visit(_ clause: IfConfigClauseSyntax) -> SyntaxVisitorContinueKind {
        let id = spans.count
        let start = clause.poundKeyword.positionAfterSkippingLeadingTrivia.utf8Offset
        let body = clause.elements?.position.utf8Offset ?? clause.endPosition.utf8Offset
        spans.append((start, body, clause.endPositionBeforeTrailingTrivia.utf8Offset))
        probe += clause.poundKeyword.text + " " + (clause.condition?.trimmedDescription ?? "")
        probe += "\nstruct ModoraBranch\(id) {}\n"
        return .visitChildren
    }
    override func visitPost(_ node: IfConfigDeclSyntax) {
        let start = node.poundEndif.positionAfterSkippingLeadingTrivia.utf8Offset
        let end = node.poundEndif.endPositionBeforeTrailingTrivia.utf8Offset
        spans.append((start, end, end))
        probe += "#endif\n"
    }
}

func activeSource(_ input: String) throws -> SourceFileSyntax {
    let tree = Parser.parse(source: input)
    let visitor = Branches(viewMode: .sourceAccurate)
    visitor.walk(tree)
    if visitor.spans.isEmpty { return tree }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("Conditions.swift")
    try visitor.probe.write(to: file, atomically: true, encoding: .utf8)
    let env = ProcessInfo.processInfo.environment
    var flags = ["swiftc", "-frontend", "-dump-ast"]
    if let sdk = env["SDKROOT"], !sdk.isEmpty { flags += ["-sdk", sdk] }
    if let target = env["SWIFT_TARGET"] { flags += ["-target", target] }
    if let version = env["SWIFT_VERSION"] {
        flags += ["-swift-version", version.replacingOccurrences(of: ".0", with: "")]
    }
    for flag in (env["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ?? "").split(separator: " ")
    where !flag.hasPrefix("$") {
        flags += ["-D", String(flag)]
    }
    for (key, flag) in [("MODORA_IMPORT_PATHS", "-I"), ("MODORA_FRAMEWORK_PATHS", "-F")] {
        for path in (env[key] ?? "").split(separator: ":") { flags += [flag, String(path)] }
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    task.arguments = flags + [file.path]
    let pipe = Pipe()
    task.standardOutput = pipe
    try task.run()
    let ast = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { exit(1) }
    var bytes = Array(input.utf8)
    for (id, span) in visitor.spans.enumerated() {
        let active = ast.contains("\"ModoraBranch\(id)\"")
        for i in span.0..<(active ? span.1 : span.2) where bytes[i] != 10 { bytes[i] = 32 }
    }
    return Parser.parse(source: String(decoding: bytes, as: UTF8.self))
}

let environment = ProcessInfo.processInfo.environment
let mode = environment["MODORA_GRAPH_MODE"]
var identities = [String]()

var count = 0
var providers = [String: String]()
var routes = [String: String]()
var scopes = [String: String]()
var moduleProviders = Set<String>()
var factoryEdges = [String: [String]]()
var requests = [String: [String]]()
var errors = [String]()
var links = [String: String]()
let inputs = try CommandLine.arguments.dropFirst().map { file in
    (file, try activeSource(String(contentsOfFile: file, encoding: .utf8)))
}
// SwiftParser 在语法错误后仍会尽力返回部分语法树。严格核对不能把恢复出的
// 残缺声明当成完整输入；报告只给文件序号，避免包含工程路径和业务源码。
if environment["MODORA_GRAPH_STRICT"] == "1" {
    for (index, input) in inputs.enumerated() where input.1.hasError {
        errors.append("invalid Swift syntax in source #\(index + 1)")
    }
}
// 手写注册的附加协议可以出现在其他文件。收集原始拼写，待所有类型别名
// 读取完成后统一解析，避免扩展先于本体或别名时漏掉可能的服务提供者。
func nestedName(_ member: MemberBlockItemSyntax) -> String? {
    let decl = member.decl
    return decl.as(ClassDeclSyntax.self)?.name.text
        ?? decl.as(StructDeclSyntax.self)?.name.text
        ?? decl.as(EnumDeclSyntax.self)?.name.text
        ?? decl.as(ActorDeclSyntax.self)?.name.text
        ?? decl.as(TypeAliasDeclSyntax.self)?.name.text
}

var extensionMembers = [String: Set<String>]()
var extendedTypes = Set<String>()
// 先收集类型，再读取工厂，结果不依赖文件的传入顺序。扩展中的重载不能静默覆盖原签名。
for (_, tree) in inputs where mode != "manifest" {
    for statement in tree.statements {
        if let alias = statement.item.as(TypeAliasDeclSyntax.self),
            alias.genericParameterClause == nil
        {
            aliases[alias.name.text, default: []].append(alias.initializer.value.trimmedDescription)
        }
        let cls = statement.item.as(ClassDeclSyntax.self)
        let value = statement.item.as(StructDeclSyntax.self)
        let ext = statement.item.as(ExtensionDeclSyntax.self)
        if let ext, mode == "catalog" {
            let spelling = ext.extendedType.trimmedDescription
            if ext.inheritanceClause != nil { extendedTypes.insert(spelling) }
            extensionMembers[spelling, default: []].formUnion(
                ext.memberBlock.members.compactMap(nestedName)
            )
        }
        guard let name = cls?.name.text ?? value?.name.text ?? ext?.extendedType.trimmedDescription,
            let members = cls?.memberBlock.members ?? value?.memberBlock.members
                ?? ext?.memberBlock.members
        else { continue }
        for member in members {
            guard let initializer = member.decl.as(InitializerDeclSyntax.self) else { continue }
            let types = initializer.signature.parameterClause.parameters.map {
                $0.type.trimmedDescription
            }
            constructors[name, default: []].append(types)
        }
    }
}
let extraConformances = Set(extendedTypes.map(contractName))
var extendedNames = [String: Set<String>]()
for (spelling, names) in extensionMembers {
    extendedNames[contractName(spelling), default: []].formUnion(names)
}
let ranks = ["application": 0, "scene": 1, "session": 2, "module": 3, "page": 4]
let knownScopes = Set(ranks.keys).union(["transient"])
var reportPaths = [String: String]()
if environment["MODORA_GRAPH_REPORT"] != nil {
    for (index, path) in Set(inputs.map { $0.0 }).sorted().enumerated() {
        reportPaths[path] = String(index) + "/" + URL(fileURLWithPath: path).lastPathComponent
    }
}
// 目录只保留文件序号和位置。绝对路径、源码、URL 常量均不写入共享报告。
// 静态段按 Swift 字符串的规范等价规则比较，动态段只需要保留通配语义。
var facts = [[String: Any]]()
for (index, input) in inputs.enumerated() {
    let (file, tree) = input
    let locations = mode == "catalog" ? SourceLocationConverter(fileName: "", tree: tree) : nil
    for statement in tree.statements {
        // 路由提供者可以是结构体或枚举，每组只有一个注册锚点。普通页面无需注册锚点。
        let record = statement.item.as(ClassDeclSyntax.self)
        let group = statement.item.as(StructDeclSyntax.self)
        let enumeration = statement.item.as(EnumDeclSyntax.self)
        guard let attributes = record?.attributes ?? group?.attributes ?? enumeration?.attributes,
            let members = record?.memberBlock.members ?? group?.memberBlock.members
                ?? enumeration?.memberBlock.members
        else {
            continue
        }
        #if compiler(<5.10)
        let name =
            record?.identifier.text ?? group?.identifier.text ?? enumeration?.identifier.text ?? ""
        #else
        let name = record?.name.text ?? group?.name.text ?? enumeration?.name.text ?? ""
        #endif
        let markers = attributes.compactMap {
            $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription.split(separator: ".").last
        }
        guard
            markers.contains(where: {
                registrationMarkers.contains(String($0))
            })
        else {
            continue
        }
        count += 1
        identities.append(
            [environment["MODORA_GRAPH_MODULE"], name].compactMap { $0 }.joined(separator: ".")
        )
        if mode == "manifest" { continue }
        func fact(_ kind: String, _ position: AbsolutePosition, _ fields: [String: Any]) {
            guard let location = locations?.location(for: position) else { return }
            var row = fields
            row["kind"] = kind
            row["owner"] = name
            row["file"] = index
            row["line"] = location.line
            row["column"] = location.column
            facts.append(row)
        }
        // 每个路由组只记一条归属边。owner 仍是注册锚点；省略参数或显式 nil
        // 表示独立路由。动态表达式仅保存空标识，禁止将源码写进共享报告。
        if mode == "catalog" {
            for attribute in attributes {
                guard let macro = attribute.as(AttributeSyntax.self),
                    macro.attributeName.trimmedDescription.split(separator: ".").last
                        == "RouteProvider",
                    case .argumentList(let args) = macro.arguments,
                    let value = args.first?.expression,
                    !value.is(NilLiteralExprSyntax.self)
                else { continue }
                var target = ""
                if let ref = value.as(MemberAccessExprSyntax.self),
                    ref.trimmedDescription.hasSuffix(".self"), let base = ref.base
                {
                    // 宏把元类型表达式复制到组内成员。局部类型与扩展中的别名可能
                    // 遮蔽同名顶层类型，此时不能以顶层注册成功作为绑定成功的证据。
                    let raw = base.trimmedDescription
                    if let first = raw.split(separator: ".").first.map(String.init),
                        !members.contains(where: { nestedName($0) == first }),
                        extendedNames[name]?.contains(first) != true
                    {
                        target = catalogName(contractName(raw))
                    }
                }
                fact(
                    "binding",
                    value.positionAfterSkippingLeadingTrivia,
                    ["applicationOwner": target]
                )
            }
        }
        // 手写映射和宏声明共用模板检查。非字面量、扩展遵循或动态注册只标记待核实。
        var templates: [ExprSyntax] = []
        if mode == "catalog", markers.contains("Registered") {
            let inheritance =
                record?.inheritanceClause ?? group?.inheritanceClause
                ?? enumeration?.inheritanceClause
            let inherited =
                inheritance?.inheritedTypes.map {
                    $0.type.trimmedDescription.split(separator: ".").last
                } ?? []
            // 仅有明确的映射职责时，计算属性只影响路径。额外遵循可能是自定义的
            // 服务协议，不能维护协议名白名单来猜测它是否提供服务。
            let mapping = inherited.contains("DeepLinkMapping")
            if !mapping || inherited.count != 1 || extraConformances.contains(name) {
                unresolved("manual registration: " + name, mayProvideServices: true)
            }
            if mapping,
                let binding = members.compactMap({ $0.decl.as(VariableDeclSyntax.self) })
                    .first(where: { property in
                        property.modifiers.contains { $0.name.text == "static" }
                            && property.bindings.first?.pattern.trimmedDescription == "pattern"
                    })?.bindings.first, let expression = binding.initializer?.value
            {
                templates.append(expression)
            } else if mapping {
                unverified.insert("dynamic DeepLink: " + name)
            }
        }
        if markers.contains("DeepLink") || markers.contains("DeepLinkProvider") {
            let groups =
                [attributes]
                + members.compactMap { $0.decl.as(FunctionDeclSyntax.self)?.attributes }
            for group in groups {
                for item in group {
                    guard let attr = item.as(AttributeSyntax.self),
                        attr.attributeName.trimmedDescription.split(separator: ".").last
                            == "DeepLink",
                        case .argumentList(let args) = attr.arguments
                    else { continue }
                    templates += args.filter { $0.label == nil }.map { $0.expression }
                }
            }
        }
        for expression in templates {
            guard
                let literal = expression.as(StringLiteralExprSyntax.self),
                literal.segments.count == 1,
                let path = literal.segments.first?.as(StringSegmentSyntax.self)?.content
                    .text,
                !path.contains("\\")
            else {
                // 字符串插值和转义必须由编译器求值。只检查首段会误报路径冲突。
                unverified.insert("dynamic DeepLink: " + name)
                continue
            }
            let parts = path.split(separator: "/")
            let fields = parts.filter { $0.hasPrefix(":") }.map {
                String($0.dropFirst())
            }
            guard path.hasPrefix("/"), !path.contains("//"), !path.contains("?"),
                !path.contains("%"), !path.contains("#"),
                path == "/" || !path.hasSuffix("/"),
                !parts.contains("."), !parts.contains(".."), !fields.contains(""),
                Set(fields).count == fields.count
            else {
                errors.append("invalid DeepLink pattern in " + name)
                continue
            }
            if mode == "catalog" {
                let segments = parts.map { part -> String in
                    if part.hasPrefix(":") { return "*" }
                    let text = String(part).precomposedStringWithCanonicalMapping
                    return Data(SHA256.hash(data: Data(text.utf8)))
                        .base64EncodedString()
                }
                fact(
                    "link",
                    literal.positionAfterSkippingLeadingTrivia,
                    ["segments": segments]
                )
                // 同一产品可能按策略创建多个解析器，汇总时才知道是否同时生效。
                continue
            }
            for other in links.keys {
                let pattern = other.split(separator: "/")
                if parts.count == pattern.count
                    && zip(parts, pattern).allSatisfy({
                        $0 == $1 || $0.hasPrefix(":") || $1.hasPrefix(":")
                    })
                {
                    errors.append("ambiguous DeepLink " + other + " / " + path)
                }
            }
            links[path] = name
        }
        // 同一构建可能含有多个同名文件。脱敏后仍按完整输入路径的稳定顺序区分它们。
        let owner = (reportPaths[file] ?? file) + "/" + name
        let uses = Uses(viewMode: .sourceAccurate)
        // 独立服务与模块工厂共享协议命名空间。只识别语法中明确声明的元类型。
        for attribute in attributes {
            guard let macro = attribute.as(AttributeSyntax.self),
                macro.attributeName.trimmedDescription.split(separator: ".").last == "Service"
            else { continue }
            if case .argumentList(let args) = macro.arguments, let first = args.first,
                first.label == nil, !first.expression.is(NilLiteralExprSyntax.self)
            {
                // 显式传入的计算元类型不等价于省略参数，不能假定它注册了实现类。
                guard let ref = first.expression.as(MemberAccessExprSyntax.self),
                    ref.trimmedDescription.hasSuffix(".self"), let contract = ref.base
                else {
                    unresolved("dynamic service contract: " + name, mayProvideServices: true)
                    continue
                }
                uses.factories.append(contractName(contract.trimmedDescription))
            } else {
                uses.factories.append(name)
            }
        }
        if markers.contains("Service"), let key = uses.factories.first {
            uses.scopes[key] = "session"
            for attr in attributes {
                guard let macro = attr.as(AttributeSyntax.self),
                    case .argumentList(let args) = macro.arguments,
                    let value = args.first(where: { $0.label?.text == "scope" })?.expression
                else { continue }
                uses.scopes[key] = String(value.trimmedDescription.split(separator: ".").last ?? "")
            }
        }
        for member in members {
            let decl = member.decl
            #if compiler(<5.10)
            let function = decl.as(FunctionDeclSyntax.self)?.identifier.text
            #else
            let function = decl.as(FunctionDeclSyntax.self)?.name.text
            #endif
            if let method = decl.as(FunctionDeclSyntax.self),
                method.attributes.contains(where: {
                    $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription.split(
                        separator: "."
                    ).last == "Route"
                }), let request = method.signature.parameterClause.parameters.first
            {
                let key = contractName(request.type.trimmedDescription)
                uses.positions[key] = request.positionAfterSkippingLeadingTrivia
                uses.routes.append(key)
            }
            if let property = decl.as(VariableDeclSyntax.self),
                let wrapper = property.attributes.compactMap({ $0.as(AttributeSyntax.self) }).first(
                    where: { attribute in
                        let type = attribute.attributeName
                        let name =
                            type.as(IdentifierTypeSyntax.self)?.name
                            ?? type.as(MemberTypeSyntax.self)?.name
                        if let qualified = type.as(MemberTypeSyntax.self),
                            !injectionModules.contains(qualified.baseType.trimmedDescription)
                        {
                            return false
                        }
                        return name?.text == "Injected"
                    })
            {
                // 必选包装器可以把类型写在属性标注或泛型参数中。只读取显式契约，
                // 不遍历业务对象，也不把 OptionalInjected 和 LazyInjected 当成立即依赖。
                let type = wrapper.attributeName
                let arguments =
                    type.as(IdentifierTypeSyntax.self)?.genericArgumentClause
                    ?? type.as(MemberTypeSyntax.self)?.genericArgumentClause
                if let contract = property.bindings.first?.typeAnnotation?.type.trimmedDescription
                    ?? arguments?.arguments.first?.argument.trimmedDescription
                {
                    let key = contractName(contract)
                    if shadowed(key, at: property) {
                        unverified.insert("injection: " + owner)
                    } else {
                        uses.dependencies.append(key)
                    }
                } else {
                    unverified.insert("injection: " + owner)
                }
            }
            uses.section =
                decl.as(VariableDeclSyntax.self)?.bindings.first?.pattern.trimmedDescription
                ?? function ?? ""
            if mode == "catalog", ["factories", "provides", "destinations"].contains(uses.section) {
                let module = markers.contains("BizModule") || markers.contains("SubApp")
                guard (uses.section == "destinations" ? markers.contains("SubApp") : module),
                    let property = decl.as(VariableDeclSyntax.self),
                    property.modifiers.contains(where: {
                        ["static", "class"].contains($0.name.text)
                    }),
                    let binding = property.bindings.first
                else { continue }
                guard let array = declaredArray(binding) else {
                    unresolved(
                        "dynamic list: " + name,
                        mayProvideServices: uses.section != "destinations"
                    )
                    continue
                }
                for element in array.elements {
                    let expression = element.expression
                    if uses.section == "provides" {
                        guard let ref = expression.as(MemberAccessExprSyntax.self),
                            ref.trimmedDescription.hasSuffix(".self"), let base = ref.base
                        else {
                            unresolved("dynamic provided type: " + name, mayProvideServices: true)
                            continue
                        }
                        uses.services.append(contractName(base.trimmedDescription))
                    } else if let call = expression.as(FunctionCallExprSyntax.self),
                        [
                            ".init", ".typed", "ServiceFactory", "ServiceFactory.typed",
                            "ModoraService.ServiceFactory.typed", "ModuleDestination"
                        ].contains(call.calledExpression.trimmedDescription)
                    {
                        let previous = uses.factories.count + uses.routes.count
                        uses.walk(call)
                        if previous == uses.factories.count + uses.routes.count {
                            unresolved(
                                "dynamic registration: " + name,
                                mayProvideServices: uses.section != "destinations"
                            )
                        }
                    } else {
                        unresolved(
                            "dynamic registration: " + name,
                            mayProvideServices: uses.section != "destinations"
                        )
                    }
                }
                continue
            }
            let previousCount = uses.factories.count
            uses.walk(decl)
            // 计算属性可直接返回外部列表，语法树中没有任何调用节点可供访问器识别。
            if uses.section == "factories", uses.factories.count == previousCount {
                unresolved("factory list: " + owner, mayProvideServices: true)
            }
        }
        for key in uses.services { scopes[key] = "module" }
        moduleProviders.formUnion(uses.services)
        if markers.contains("BizModule") || markers.contains("SubApp") {
            moduleProviders.formUnion(uses.factories)
        }
        for key in uses.factories {
            if let scope = uses.scopes[key], knownScopes.contains(scope) { continue }
            unverified.insert("scope: " + key)
        }
        scopes.merge(uses.scopes) { _, value in value }
        factoryEdges.merge(uses.factoryRequests) { _, value in value }
        for key in uses.services + uses.factories {
            if mode == "catalog" {
                let edges = uses.typed.contains(key) ? uses.factoryRequests[key] ?? [] : []
                let scope = scopes[key] ?? ""
                fact(
                    "service",
                    uses.positions[key] ?? statement.positionAfterSkippingLeadingTrivia,
                    [
                        "contract": catalogName(key),
                        "scope": knownScopes.contains(scope) ? scope : "",
                        "moduleProvider": moduleProviders.contains(key),
                        "dependencies": edges.map(catalogName)
                    ]
                )
            }
            if let prior = providers[key] {
                errors.append("duplicate service \(key) in \(prior), \(owner)")
            }
            if uses.factories.contains(key) {
                let node = owner + "#" + key
                providers[key] = node
                requests[node] = uses.factoryRequests[key] ?? []
            } else {
                providers[key] = owner
            }
        }
        for key in uses.routes {
            fact(
                "route",
                uses.positions[key] ?? statement.positionAfterSkippingLeadingTrivia,
                ["contract": catalogName(key)]
            )
            if let prior = routes[key] {
                errors.append("duplicate route \(key) in \(prior), \(owner)")
            }
            routes[key] = owner
        }
        requests[owner] = uses.dependencies
    }
}

// 只有显式收集 Target 目录时才遍历普通对象。使用点不表示实例创建关系，
// 不能把它们放进工厂依赖图，否则会将按需访问误报成构造循环。
// Swift 优先解析当前声明可见的泛型参数和嵌套类型。仅凭同名不能证明它是模块顶层服务。
// 同时检查限定名首段，避免把局部命名空间误认为同名模块。
func shadowed(_ name: String, at property: VariableDeclSyntax) -> Bool {
    guard let first = name.split(separator: ".").first else { return true }
    var current = property.parent
    while let scope = current {
        if let members = scope.as(MemberBlockItemListSyntax.self) {
            if members.contains(where: { nestedName($0) == String(first) }) { return true }
        }
        if scope.is(DeclSyntax.self) {
            for child in scope.children(viewMode: .sourceAccurate) {
                if let clause = child.as(GenericParameterClauseSyntax.self),
                    clause.parameters.contains(where: { $0.name.text == first })
                {
                    return true
                }
            }
        }
        current = scope.parent
    }
    return false
}

final class InjectionSites: SyntaxVisitor {
    let locations: SourceLocationConverter
    let index: Int
    let importsService: Bool
    var sites = [[String: Any]]()

    init(tree: SourceFileSyntax, index: Int) {
        self.index = index
        locations = SourceLocationConverter(fileName: "", tree: tree)
        importsService = tree.statements.contains { statement in
            guard let path = statement.item.as(ImportDeclSyntax.self)?.path.trimmedDescription
            else { return false }
            return injectionModules.contains(path)
        }
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ property: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        for attribute in property.attributes {
            guard let wrapper = attribute.as(AttributeSyntax.self) else { continue }
            let simple = wrapper.attributeName.as(IdentifierTypeSyntax.self)
            let qualified = wrapper.attributeName.as(MemberTypeSyntax.self)
            guard
                simple != nil
                    || injectionModules.contains(qualified?.baseType.trimmedDescription ?? ""),
                let kind = simple?.name.text ?? qualified?.name.text,
                ["Injected", "OptionalInjected", "LazyInjected"].contains(kind)
            else { continue }

            let arguments = simple?.genericArgumentClause ?? qualified?.genericArgumentClause
            var type =
                arguments?.arguments.first?.argument.trimmedDescription
                ?? property.bindings.first?.typeAnnotation?.type.trimmedDescription ?? ""
            if kind == "LazyInjected", case .argumentList(let args) = wrapper.arguments,
                let value = args.first?.expression.as(MemberAccessExprSyntax.self),
                value.trimmedDescription.hasSuffix(".self")
            {
                type = value.base?.trimmedDescription ?? ""
            }
            if kind == "OptionalInjected", type.hasSuffix("?") { type.removeLast() }
            if type.hasPrefix("(any "), type.hasSuffix(")") {
                type = String(type.dropFirst().dropLast())
            }
            if type.hasPrefix("any ") { type.removeFirst(4) }
            if shadowed(type, at: property) { type = "" }
            // 不在报告中拼接任意表达式、注释、初始化值或绝对路径。
            let position = locations.location(for: wrapper.positionAfterSkippingLeadingTrivia)
            sites.append([
                "file": index, "line": position.line, "column": position.column, "kind": kind,
                "contract": catalogName(type), "explicit": qualified != nil,
                "imported": importsService
            ])
        }
        return .visitChildren
    }
}

// 仅传递简单声明名和单层模块限定名。泛型、组合协议和复杂类型交由编译器确认。
func catalogName(_ name: String) -> String {
    let pattern = #"^[\p{L}_][\p{L}\p{N}_]*(\.[\p{L}_][\p{L}\p{N}_]*)?$"#
    return name.range(of: pattern, options: .regularExpression) == nil ? "" : name
}

func catalog() -> [String: Any] {
    var types = Set<String>()
    var sites = [[String: Any]]()
    for (index, input) in inputs.enumerated() {
        let visitor = InjectionSites(tree: input.1, index: index)
        visitor.walk(input.1)
        sites += visitor.sites
        for statement in input.1.statements {
            let decl = statement.item
            if let name = decl.as(ClassDeclSyntax.self)?.name.text
                ?? decl.as(StructDeclSyntax.self)?.name.text
                ?? decl.as(ProtocolDeclSyntax.self)?.name.text
                ?? decl.as(EnumDeclSyntax.self)?.name.text
            {
                types.insert(name)
            }
        }
    }
    return [
        "graphVersion": 3, "hasUnknownServiceProviders": hasUnknownServiceProviders, "facts": facts,
        "fileCount": inputs.count,
        "sites": sites, "types": types.sorted(),
        "providers": providers.keys.sorted().map(catalogName),
        "external": externalDependencies.sorted().map(catalogName),
        "registrations": identities.sorted(), "opaque": !unverified.isEmpty
    ]
}

var visited = Set<String>()
func visit(_ current: String, _ path: [String]) {
    if path.contains(current) {
        errors.append("cycle: " + (path + [current]).joined(separator: " -> "))
        return
    }
    guard visited.insert(current).inserted else {
        return
    }
    for key in requests[current] ?? [] {
        guard let provider = providers[key] else {
            if environment["MODORA_GRAPH_PARTIAL"] == "1" || key.contains(".") || key.contains("<")
                || aliases[key] != nil
            {
                // 分目标收集时先保留外部边。只有汇总后仍缺少提供者，才算没有完成验证。
                if mode == "catalog" {
                    externalDependencies.insert(key)
                } else {
                    unverified.insert("external dependency: " + key)
                }
                continue
            }
            errors.append("missing service \(key) for \(current)")
            continue
        }
        visit(provider, path + [current])
    }
}
for name in requests.keys.sorted() {
    visit(name, [])
}
// 与 ServiceScope.permits 对齐。transient 继承上层约束，避免借临时工厂绕过作用域检查。
for (key, scope) in scopes.sorted(by: { $0.key < $1.key }) {
    guard let parent = ranks[scope] else { continue }
    var stack = factoryEdges[key] ?? []
    var seen = Set<String>()
    while let child = stack.popLast() {
        guard seen.insert(child).inserted, let target = scopes[child] else { continue }
        // 模块可独立卸载。共享缓存即使通过同寿命的模块工厂取得服务，也必须拒绝。
        if ["application", "scene", "session"].contains(scope), moduleProviders.contains(child) {
            errors.append("lifetime: \(key) (\(scope)) -> module provider \(child)")
        } else if target == "transient" {
            stack += factoryEdges[child] ?? []
        } else if let rank = ranks[target], rank > parent {
            errors.append("lifetime: \(key) (\(scope)) -> \(child) (\(target))")
        }
    }
}
for error in errors {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
}
// 诊断与正常输出使用独立通道。即使校验失败，CI 也能读取结构化结果。
if let destination = environment["MODORA_GRAPH_REPORT"] {
    let data = try JSONSerialization.data(
        withJSONObject: [
            "registrations": identities.sorted(), "dependencies": requests, "scopes": scopes,
            "unverified": unverified.sorted(), "errors": errors.sorted()
        ] as [String: Any],
        options: [.sortedKeys]
    )
    try data.write(to: URL(fileURLWithPath: destination), options: .atomic)
}
if !errors.isEmpty { exit(1) }
if mode == "catalog" {
    let data = try JSONSerialization.data(withJSONObject: catalog(), options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    exit(0)
}
switch mode {
case "manifest": print(identities.sorted().joined(separator: "\n"))
case "graph":
    let report: [String: Any] = [
        "deepLinks": links, "registrations": identities.sorted(), "services": providers,
        "scopes": scopes,
        "routes": routes, "dependencies": requests
    ]
    let data = try JSONSerialization.data(
        withJSONObject: report,
        options: [.sortedKeys, .prettyPrinted]
    )
    print(String(decoding: data, as: UTF8.self))
default: print(count)
}
