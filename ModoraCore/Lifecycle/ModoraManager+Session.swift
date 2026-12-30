import Foundation

extension ModoraManager {
    /// 重置时先退出当前页面，再按实际依赖顺序释放实例，最后清除对应作用域的服务。
    func applyReset(_ scope: ResetScope) {
        releaseResolvedScopes()
        history.removeAll()
        canGoBack = false
        if let id = activeModuleID, let current = modulesByID[id] {
            presentationOperations?.exitModule(current)
        }
        moduleOperations?.releaseBatch(
            dependencies.graph.releaseOrder(storage.creationOrder).filter {
                scope == .allInstances || $0.type.lifetime == .session
            }
        )
        serviceCache?.resetSession(to: contextGeneration)
        if scope == .allInstances {
            serviceCache = nil
        }
        if scope == .session {
            logs.removeAll()
        }
        lastError = nil
    }
}
