import Foundation
import SwiftParser
import SwiftSyntax

// 只分析源文件中可以直接识别的声明和服务请求。扩展、别名等动态关系仍由容器校验。
// SwiftSyntax 新旧版本访问成员和参数的接口不同，分支只影响语法读取。
private let registrationMarkers: Set<String> = ["SubApp", "BizModule", "Registered"]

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
        guard let type = statement.item.as(ClassDeclSyntax.self) else {
            continue
        }
        #if compiler(<5.10)
        guard let attributes = type.attributes else {
            continue
        }
        let name = type.identifier.text
        #else
        let attributes = type.attributes
        let name = type.name.text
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
        for member in type.memberBlock.members {
            let decl = member.decl
            #if compiler(<5.10)
            let function = decl.as(FunctionDeclSyntax.self)?.identifier.text
            #else
            let function = decl.as(FunctionDeclSyntax.self)?.name.text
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
