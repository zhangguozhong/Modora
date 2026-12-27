import ModoraCore

extension ModoraManager {
    package func retainResult(
        _ result: Any,
        lease: ScopeLease,
        router: ModuleRouter,
        deferred: Bool,
        scope: ResourceScope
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
}
