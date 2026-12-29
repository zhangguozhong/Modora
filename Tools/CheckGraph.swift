import Foundation
import SwiftParser
import SwiftSyntax

// 只分析源文件中可以直接识别的声明和服务请求。扩展、别名等动态关系仍由容器校验。
// SwiftSyntax 新旧版本访问成员和参数的接口不同，分支只影响语法读取。
private let registrationMarkers: Set<String> = [
    "SubApp", "BizModule", "Registered", "RouteProvider", "Service", "DeepLink", "DeepLinkProvider"
]

final class Uses: SyntaxVisitor {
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
            services.append(base.trimmedDescription)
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
        guard member == "self", let key = argument?.base?.trimmedDescription else {
            return .visitChildren
        }
        let name = call.calledExpression.trimmedDescription.split(separator: ".").last
        switch (section, name) {
        case ("inject", "resolve"), ("build", "resolve"): dependencies.append(key)
        case ("factories", "init"), ("factories", "ServiceFactory"):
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
            // 解析直接写出的构造依赖，不对不透明辅助函数或捕获的外部对象作推断。
            let nested = Uses(viewMode: .sourceAccurate)
            nested.section = "build"
            nested.walk(call)
            factoryRequests[key] = nested.dependencies
            return .skipChildren
        case ("destinations", "init"), ("destinations", "ModuleDestination"): routes.append(key)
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
var factoryEdges = [String: [String]]()
var requests = [String: [String]]()
var errors = [String]()
var links = [String: String]()
for file in CommandLine.arguments.dropFirst() {
    let tree = try activeSource(String(contentsOfFile: file, encoding: .utf8))
    for statement in tree.statements {
        // 路由提供者可以是结构体或枚举，每组只有一个注册锚点。普通页面的 @Injectable 不生成锚点。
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
        // 清单按声明计数，冲突按每一条路径检查，包含跨文件的固定路径和占位路径交叉。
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
                    for arg in args where arg.label == nil {
                        guard
                            let path = arg.expression.as(StringLiteralExprSyntax.self)?.segments
                                .first?.as(StringSegmentSyntax.self)?.content.text
                        else { continue }
                        let parts = path.split(separator: "/")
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
                }
            }
        }
        let owner = file + "/" + name
        let uses = Uses(viewMode: .sourceAccurate)
        // 独立服务与模块工厂共享协议命名空间。只识别语法中明确声明的元类型。
        for attribute in attributes {
            guard let macro = attribute.as(AttributeSyntax.self),
                macro.attributeName.trimmedDescription.split(separator: ".").last == "Service"
            else { continue }
            if case .argumentList(let args) = macro.arguments, let first = args.first,
                first.label == nil,
                let contract = first.expression.as(MemberAccessExprSyntax.self)?.base
            {
                uses.factories.append(contract.trimmedDescription)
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
            #if compiler(>=5.10)
            if let method = decl.as(FunctionDeclSyntax.self),
                method.attributes.contains(where: {
                    $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription.split(
                        separator: "."
                    ).last == "Route"
                }), let request = method.signature.parameterClause.parameters.first
            {
                uses.routes.append(request.type.trimmedDescription)
            }
            if let property = decl.as(VariableDeclSyntax.self),
                property.attributes.contains(where: {
                    $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription.split(
                        separator: "."
                    ).last == "Injected"
                }), var contract = property.bindings.first?.typeAnnotation?.type.trimmedDescription
            {
                if contract.hasPrefix("any ") {
                    contract.removeFirst(4)
                }
                uses.dependencies.append(contract)
            }
            #endif
            uses.section =
                decl.as(VariableDeclSyntax.self)?.bindings.first?.pattern.trimmedDescription
                ?? function ?? ""
            uses.walk(decl)
        }
        for key in uses.services { scopes[key] = "module" }
        scopes.merge(uses.scopes) { _, value in value }
        factoryEdges.merge(uses.factoryRequests) { _, value in value }
        for key in uses.services + uses.factories {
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
            if let prior = routes[key] {
                errors.append("duplicate route \(key) in \(prior), \(owner)")
            }
            routes[key] = owner
        }
        requests[owner] = uses.dependencies
    }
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
let ranks = ["application": 0, "scene": 1, "session": 2, "module": 3, "page": 4]
for (key, scope) in scopes.sorted(by: { $0.key < $1.key }) {
    guard let parent = ranks[scope] else { continue }
    var stack = factoryEdges[key] ?? []
    var seen = Set<String>()
    while let child = stack.popLast() {
        guard seen.insert(child).inserted, let target = scopes[child] else { continue }
        if target == "transient" {
            stack += factoryEdges[child] ?? []
        } else if let rank = ranks[target], rank > parent {
            errors.append("lifetime: \(key) (\(scope)) -> \(child) (\(target))")
        }
    }
}
for error in errors {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
}
if !errors.isEmpty {
    exit(1)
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
