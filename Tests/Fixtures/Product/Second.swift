import Contracts
import ModoraDeepLink
import ModoraModule
import ModoraService

#if ROUTE
@RouteProvider
enum SecondRoutes {
    @Route
    static func show(_ route: Contracts.Page) -> String { "second" }
}
#elseif LINK
@DeepLink("/order/new")
struct CreateOrder: ModuleRoute { let note: String? }
#elseif LEGACY
@Registered
final class LegacyOrder: DeepLinkMapping {
    static let pattern = "/order/new"
    static func route(_ parameters: DeepLinkParameters) throws -> any ModuleRoute {
        throw DeepLinkError.noMatch
    }
}
#elseif CYCLE
@BizModule
final class SecondModule: BizModule {
    static var factories: [ServiceFactory] {
        [.typed(Contracts.B.self, scope: .page, constructor: { (_: Contracts.A) in Contracts.B() })]
    }
}
#elseif !MISSING
@Service(Contracts.B.self, scope: .page)
final class Backend: Contracts.B {}
#endif
