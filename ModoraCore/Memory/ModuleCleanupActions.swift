import Foundation

/// 持有注入期间登记的清理动作。先清空队列再逆序执行，避免重入导致重复释放。
@MainActor
final class ModuleCleanupActions {
    var actions: [@MainActor () -> Void] = []

    func release() {
        // 后登记的资源通常依赖先登记的资源，因此先拆除后登记的资源。
        let pending = actions
        actions.removeAll()
        for action in pending.reversed() {
            action()
        }
    }

    deinit {
        let pending = actions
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
