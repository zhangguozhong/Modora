import Foundation

extension ModoraManager {
    func reportError(_ error: ModoraError) {
        lastError = error
        onDiagnostic?(error.localizedDescription)
    }

    func appendLog(for item: ModuleDescriptor, message: @autoclosure () -> String) {
        guard configuration.isLoggingEnabled else {
            return
        }
        logSequence += 1
        let line = "\(logSequence)  \(item.name)  \(message())"
        if configuration.maximumLogCount > 0 {
            logs.insert(line, at: 0)
            if logs.count > configuration.maximumLogCount {
                logs.removeLast()
            }
        }
        onDiagnostic?(line)
    }
}
