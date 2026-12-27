import Foundation

extension ModoraManager {
    package func acceptsRouter(_ token: UUID, generation: UUID) -> Bool {
        contextGeneration == generation && !isDisconnected
            && (presentation?.token == token || resourceScopes[token] != nil)
    }
}
