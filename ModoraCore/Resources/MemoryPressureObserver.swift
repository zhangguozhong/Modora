import Foundation

/// 每个应用上下文持有一个系统内存压力源。无需再从代理和 UIKit 通知同时转发。
package final class MemoryPressureObserver {
    private let source = DispatchSource.makeMemoryPressureSource(
        eventMask: [.warning, .critical],
        queue: .main
    )
    package init(_ action: @escaping @MainActor () -> Void) {
        source.setEventHandler {
            Task { @MainActor in
                action()
            }
        }
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
