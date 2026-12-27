import Foundation
import SwiftParser
import SwiftSyntax

// 只分析源文件中可以直接识别的声明和服务请求。扩展、别名等动态关系仍由容器校验。
// SwiftSyntax 新旧版本访问成员和参数的接口不同，分支只影响语法读取。
private let registrationMarkers: Set<String> = [
    "SubApp", "BizModule", "Registered", "RouteProvider", "Service"
]

final class Uses: SyntaxVisitor {
    var services: [String] = []
    var routes: [String] = []
    var factories: [String] = []
    var dependencies: [String] = []
    var section = ""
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
        case ("inject", "resolve"): dependencies.append(key)
        case ("factories", "init"), ("factories", "ServiceFactory"): factories.append(key)
        case ("destinations", "init"), ("destinations", "ModuleDestination"): routes.append(key)
        default: break
        }
        return .visitChildren
    }
}

var count = 0
var providers = [String: String]()
var routes = [String: String]()
var standalone = Set<String>()
var requests = [String: [String]]()
var errors = [String]()
for file in CommandLine.arguments.dropFirst() {
    let tree = Parser.parse(source: try String(contentsOfFile: file, encoding: .utf8))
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
        standalone.formUnion(uses.factories)
        for key in uses.services + uses.factories {
            if let prior = providers[key] {
                errors.append("duplicate service \(key) in \(prior), \(owner)")
            }
            providers[key] = owner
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
        if !standalone.contains(key) {
            visit(provider, path + [current])
        }
    }
}
for name in requests.keys.sorted() {
    visit(name, [])
}
for error in errors {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
}
if !errors.isEmpty {
    exit(1)
}
print(count)
