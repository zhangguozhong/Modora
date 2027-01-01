import Foundation

extension ModoraManager {
    /// 按类型查询当前管理器中的描述信息，无需构造模块或匹配类名。
    public func descriptor(for type: any ApplicationModule.Type) -> ModuleDescriptor? {
        modulesByID[ObjectIdentifier(type)]
    }

    /// 禁用入口并撤销相关服务和路由。默认拒绝卸载仍有使用者的模块。
    /// 卸载影响当前容器中的运行状态，不移除已链接的代码。
    public func unload(_ item: ModuleDescriptor, policy: ModuleUnloadPolicy = .safe) {
        guard let local = acceptedDescriptor(for: item) else { return }
        // 上游可能已经完成创建。先请求取消，等待事务逆序补偿后再变更索引。
        if let owner = pendingUI?.owner, owner !== currentOperation {
            owner.cancelIfAffected(by: item.id, policy: policy, graph: dependencies.graph)
        }
        currentOperation?.cancelIfAffected(by: item.id, policy: policy, graph: dependencies.graph)
        // 同一调用栈中先释放组件再卸载时，确保清理命令排在卸载之前。
        releaseCoordinator.scheduleIfNeeded()
        enqueue(.unload(local, policy))
    }

    /// 恢复模块的索引，保留按需初始化行为。级联禁用的其他模块需要分别恢复。
    public func enable(_ item: ModuleDescriptor) {
        guard let local = acceptedDescriptor(for: item) else { return }
        enqueue(.enable(local))
    }

    /// 触发一次内存压力回收。当前页面、常驻模块和它们仍需要的依赖会保留。
    public func handleMemoryPressure() {
        enqueue(.sweep(.memoryPressure))
    }

    /// 销毁实例但保留入口。若仍有实例依赖该模块，容器会拒绝操作。
    public func destroyInstance(_ item: ModuleDescriptor) {
        guard let local = acceptedDescriptor(for: item) else { return }
        releaseCoordinator.scheduleIfNeeded()
        enqueue(.destroy(local))
    }

    /// 业务暂停仅阻止界面跳转，不伪造系统前后台事件，也不阻止后台服务启动。
    public func setPaused(_ value: Bool) {
        enqueue(.pause(value))
    }

    /// 描述符可能来自另一个窗口。只按类型身份查找本窗口的注册记录，
    /// 已失效来源直接拒绝，避免向新会话发送旧任务的诊断。
    private func acceptedDescriptor(for item: ModuleDescriptor) -> ModuleDescriptor? {
        guard acceptsInput else { return nil }
        guard let local = modulesByID[item.id] else {
            reportError(.moduleNotFound(item.type))
            return nil
        }
        return local
    }
}
