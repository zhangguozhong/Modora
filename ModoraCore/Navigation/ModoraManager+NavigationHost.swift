import Foundation

extension ModoraManager {
    package var permitsDelayedWrite: Bool {
        guard navigationIsActive, let operation = currentOperation, !operation.isCancelled else {
            return false
        }
        do {
            try operation.checkBudget()
            try operation.validate(in: self)
            return true
        } catch { return false }
    }
    package var retainedEntries: [PresentationEntry] {
        retentionDepth == 0 ? [] : history.entries.compactMap(\.live)
    }
}
