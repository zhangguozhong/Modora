import Contracts
import ModoraDeepLink
import ModoraModule
import ModoraService

#if ROUTE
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
