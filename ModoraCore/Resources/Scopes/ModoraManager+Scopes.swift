import Foundation

extension ModoraManager {
    func releaseResolvedScopes(affected: Set<ObjectIdentifier>? = nil) {
        finishResolvedScopes(resourceScopes.matching(affected))
    }

    func finishResolvedScopes(_ ids: Set<UUID>) {
        resourceScopes.release(ids)
        commandReview?.invalidate([])
    }
}
