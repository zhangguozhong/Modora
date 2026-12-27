import Foundation

extension ModoraManager {
    func retainResult(
        _ result: Any,
        lease: RouteLease,
        router: ModuleRouter,
        deferred: Bool,
        scope: PageScope
    ) throws -> Any {
        if let value = result as? any RouteScopeRetaining {
            return value.retainingRouteScope(lease, router: router)
        }
        if let object = result as? any RouteScopeObject {
            try lease.attach(object)
            scope.transferRoot(object, deferred: deferred)
        } else if Swift.type(of: result) is AnyClass {
            scope.transferRoot(result as AnyObject, deferred: deferred)
        }
        return result
    }

    func releaseResolvedScopes(affected: Set<ObjectIdentifier>? = nil) {
        finishResolvedScopes(routeScopes.matching(affected))
    }

    func finishResolvedScopes(_ ids: Set<UUID>) {
        routeScopes.release(ids)
    }
}
