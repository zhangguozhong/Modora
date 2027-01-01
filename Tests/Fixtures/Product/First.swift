import Contracts
import ModoraDeepLink
import ModoraModule
import ModoraService

#if OWNER || UNBOUND
@RouteProvider(Contracts.Shop.self)
enum ShopRoutes {
    @Route
    static func show(_ route: Contracts.Page) -> String { "shop" }
}
#elseif ROUTE
@RouteProvider
enum FirstRoutes {
    @Route
    static func show(_ route: Contracts.Page) -> String { "first" }
}
#elseif LINK || LEGACY
@DeepLink("/order/:id")
struct Order: ModuleRoute { let id: Int }
#else
@BizModule
final class FirstModule: BizModule {
    static var factories: [ServiceFactory] {
        #if LIFETIME
        [
            .typed(
                Contracts.A.self,
                scope: .session,
                constructor: { (_: Contracts.B) in Contracts.A() }
            )
        ]
        #else
        [.typed(Contracts.A.self, scope: .page, constructor: { (_: Contracts.B) in Contracts.A() })]
        #endif
    }
}
#endif
