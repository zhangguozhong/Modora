import Foundation

extension ModoraManager {
    func retainResult(
        _ result: Any,
        lease: RouteLease,
        router: ModuleRouter,
        scope: PageScope
    ) throws -> Any {
        if let value = result as? any RouteScopeRetaining {
            return value.retainingRouteScope(lease, router: router)
        }
        if let object = result as? any RouteScopeObject {
            try lease.attach(object)
            scope.transferRoot(object)
        } else if Swift.type(of: result) is AnyClass {
            scope.transferRoot(result as AnyObject)
        }
        return result
    }

    func releaseResolvedScopes(affected: Set<ObjectIdentifier>? = nil) {
        finishResolvedScopes(routeScopes.matching(affected), retire: affected != nil)
    }

    func finishResolvedScopes(_ ids: Set<UUID>, retire: Bool = true) {
        var owners = Set<ObjectIdentifier>()
        for id in ids {
            guard let scope = routeScopes.remove(id) else {
                continue
            }
            owners.insert(scope.owner.id)
            scope.release()
        }
        if retire {
            for id in owners {
                if let owner = modulesByID[id] {
                    retireRouteGroup(owner)
                }
            }
        }
    }

    func retireRouteGroup(_ item: ModuleDescriptor) {
        if item.routeProvider != nil, moduleStates[item.id] == .ready,
            !routeScopes.protects(item.id)
        {
            moduleStates[item.id] = .inactive
        }
    }

}
