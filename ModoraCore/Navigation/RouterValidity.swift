import Foundation

extension ModoraManager {
    package func acceptsRouter(_ token: UUID, generation: UUID) -> Bool {
        pendingNative == nil
            && (PageActivation.epoch == nil || PageActivation.epoch == pageTaskEpoch)
            && contextGeneration == generation && !isDisconnected
            && ((presentation?.token == token && permitsHostAction) || resourceScopes[token] != nil)
    }
}
