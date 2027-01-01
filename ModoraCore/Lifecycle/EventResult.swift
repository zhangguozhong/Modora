public enum EventResult: Sendable, Equatable {
    case unhandled
    case handled
    case newData
    case failed
    case timedOut
    case cancelled
    case ambiguous
}
