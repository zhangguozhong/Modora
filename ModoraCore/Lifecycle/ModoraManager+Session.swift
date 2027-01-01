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

    /// 取消未完成的准备工作，释放所有实例并清理应用和会话缓存。
    public func destroyAllInstances() {
        reset(scope: .allInstances)
    }

    /// 结束当前会话，保留应用级实例及其应用级服务。
    public func resetSession() {
        reset(scope: .session)
    }

    /// 新登录会话建立后按声明恢复预热。退出登录只负责清理，不会自动启动下一位用户的业务。
    public func startSession() {
        enqueue(.startSession)
    }
}
