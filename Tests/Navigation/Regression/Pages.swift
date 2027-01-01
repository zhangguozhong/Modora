import UIKit
import SwiftUI
import ModoraRouter
import ModoraPresentation

@MainActor
final class Page: UIViewController {
    var router: ModuleRouter?
    static var raw = 0, accepted = 0
    var appearances = 0
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemOrange
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appearances += 1
        Self.raw += 1
        if router?.task({}) != nil { Self.accepted += 1 }
    }
}
struct Visit: ModuleRoute, NavigationPolicyProviding {
    var navigationPolicy: NavigationPolicy = .standard
    var fail = false
    var release: (@MainActor () -> Void)? = nil
}
@RouteProvider
enum Pages {
    @Route
    static func edit(_ request: EditVisit, context: RouteContext) throws -> VisitEditor {
        let model = try context.resolve(VisitDraft.self)
        request.inspect(model)
        return VisitEditor(model: model)
    }

    @Route
    static func alias(_ route: AliasPage) -> UIViewController { route.page }
    @Route
    static func question(_ r: Question, context: RouteContext) throws -> AnyView {
        Counts.live += 1
        try context.onRelease { Counts.live -= 1 }
        return AnyView(Text("choice"))
    }
    @Route
    static func choose(_ r: Choice, context: RouteContext) throws -> UIViewController {
        Counts.live += 1
        try context.onRelease { Counts.live -= 1 }
        return Page()
    }
    @Route
    static func callback(_ r: Notice, context: RouteContext) throws -> UIViewController {
        Counts.live += 1
        try context.onRelease { Counts.live -= 1 }
        return Page()
    }
    @Route
    static func screen(_ r: Screen, context: RouteContext) throws -> AnyView {
        Counts.live += 1
        try context.onRelease { Counts.live -= 1 }
        return AnyView(Text(r.id.uuidString).navigationTitle("Detail"))
    }
    @Route
    static func open(_ route: Visit, context: RouteContext) throws -> UIViewController {
        Counts.live += 1
        try context.onRelease {
            Counts.live -= 1
            route.release?()
        }
        if route.fail { throw CancellationError() }
        let page = Page()
        page.router = context.router
        return page
    }
}
@MainActor
enum Counts { static var live = 0 }
@MainActor
func check(_ good: Bool, _ label: String) { log((good ? "PASS " : "FAIL ") + label) }
struct Screen: ModuleRoute, NavigationPolicyProviding {
    let id = UUID()
    let navigationPolicy = NavigationPolicy.standard
}

struct Notice: CallbackRoute { typealias Callbacks = () -> Void }

struct Choice: ResultRoute { typealias Result = Int }

struct Question: ResultRoute, NavigationPolicyProviding {
    typealias Result = Int
    let navigationPolicy = NavigationPolicy.standard
}
struct AliasPage: ModuleRoute { let page: UIViewController }
