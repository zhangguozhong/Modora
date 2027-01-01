import Foundation

extension ModoraManager {
    package func reportError(_ error: ModoraError) {
        scheduler.running?.failure = error
        lastError = error
        onDiagnostic?(error.localizedDescription)
    }

    package func appendLog(for item: ModuleDescriptor, message: @autoclosure () -> String) {
        guard configuration.diagnostics.isEnabled else {
            return
        }
        logSequence += 1
        let line = "\(logSequence)  \(item.name)  \(message())"
        if configuration.diagnostics.maximumLogCount > 0 {
            logs.insert(line, at: 0)
            if logs.count > configuration.diagnostics.maximumLogCount {
                logs.removeLast()
            }
        }
        onDiagnostic?(line)
    }
}
