import Foundation

/// 持有注入期间登记的清理动作。先清空队列再逆序执行，避免重入导致重复释放。
@MainActor
package final class CleanupActions {
    package var actions: [@MainActor () -> Void] = []

    // 清理任务和观察者后，业务仍可在 moduleWillDestroy 中访问已注入的服务。
    // 只有该回调结束，才使属性绑定失效。
    var bindings: [@MainActor () -> Void] = []

    package func invalidate() {
        let pending = bindings
        bindings.removeAll()
        for action in pending.reversed() {
            action()
        }
    }

    package func release() {
        // 后登记的资源通常依赖先登记的资源，因此先拆除后登记的资源。
        let pending = actions
        actions.removeAll()
        for action in pending.reversed() {
            action()
        }
    }

    deinit {
        let pending = bindings + actions
        // 宿主未主动销毁容器时也要清理。只捕获动作列表，不延长自身生命周期。
        if !pending.isEmpty {
            Task { @MainActor in
                for action in pending.reversed() {
                    action()
                }
            }
        }
    }
}
