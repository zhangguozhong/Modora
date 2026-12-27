import Foundation
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService
import XCTest

struct DetailRequest: ModuleRoute {
    let number: Int
}
struct EmptyRequest: ModuleRoute {}
struct InvalidRequest: ModuleRoute {}
struct InlineRequest: ModuleRoute {}
struct ExtraRequest: ModuleRoute {}
final class PageValue {}
final class OptionalValue {}
final class DeferredValue {}

@MainActor
protocol SourceAPI: AnyObject {
    var prepared: Bool {
        get
    }
}

@BizModule
final class RouteSource: BizModule, SourceAPI {
    static var provides: [Any.Type] {
        [SourceAPI.self]
    }
    static var factories: [ServiceFactory] {
        [
            ServiceFactory(PageValue.self, scope: .page) {
                PageValue()
            },
            ServiceFactory(DeferredValue.self, scope: .transient) {
                DeferredValue()
            }
        ]
    }
    var prepared = false
    func prepare() async throws {
        prepared = true
    }
}

@Injectable
@MainActor
final class DetailModel {
    @Injected
    var reference: PageValue
    @OptionalInjected
    var unavailable: OptionalValue?
    @LazyInjected(DeferredValue.self)
    var later
}

@Injectable
@MainActor
struct DetailPage {
    let model: DetailModel
    let number: Int
    let router: ModuleRouter
    @Injected
    var reference: PageValue
    @Injected
    var api: any SourceAPI
}

@RouteProvider
struct DetailRoutes {
    @Route
    private func detail(_ request: DetailRequest, context: RouteContext) throws -> DetailPage {
        let model = try context.bind(DetailModel())
        return DetailPage(model: model, number: request.number, router: context.router)
    }

    @Route
    func empty(_ request: EmptyRequest) -> String {
        "empty"
    }

    @Route
    func failed(_ request: InvalidRequest, context: RouteContext) throws -> Int {
        _ = try context.resolve(PageValue.self)
        throw CancellationError()
    }
}

@SubApp
final class InlineApp: SubApplication {
    @Injected
    var api: any SourceAPI
    @Route
    func read(_ request: InlineRequest, router: ModuleRouter) -> Bool {
        api.prepared
    }
}

@RouteProvider(InlineApp.self)
struct ExtraRoutes {
    @Route
    func other(_ request: ExtraRequest, context: RouteContext) throws -> Bool {
        try context.application(InlineApp.self).api.prepared
    }
}
