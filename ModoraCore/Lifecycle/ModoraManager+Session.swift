import Foundation

extension ModoraManager {
    /// 只恢复宿主已经到达的生命周期阶段。重入注销后不得启动下一个阶段。
    func resumeSession() async {
        guard !isDisconnected else {
            return
        }
        // 三段预热属于一次登录，业务回调可以在任意阶段请求退出。
        let epoch = contextGeneration
        await prewarmScene(.sessionStart, generation: epoch)
        guard epoch == contextGeneration else {
            return
        }
        if lifecycle.scene != nil {
            await prewarmScene(.sceneConnection, generation: epoch)
        }
        guard epoch == contextGeneration else {
            return
        }
        if lifecycle.hasActivated {
            await prewarmScene(.firstActivation, generation: epoch)
        }
    }

    /// 重置时先退出当前页面，再按实际依赖顺序释放实例，最后清除对应作用域的服务。
    func applyReset(_ scope: ResetScope) {
        releaseResolvedScopes()
        history.removeAll()
        canGoBack = false
        if let current = storage.creationOrder.first(where: {
            $0.id == activeModuleID
        }) {
            exitModule(current)
        }
        for item in dependencies.graph.releaseOrder(storage.creationOrder)
        where scope == .allInstances || item.type.lifetime == .session {
            releaseModuleInstance(item)
        }
        serviceContainer.session.removeAll()
        if scope == .allInstances {
            serviceContainer = ServiceContainer()
        }
        if scope == .session {
            logs.removeAll()
        }
        lastError = nil
    }
}
