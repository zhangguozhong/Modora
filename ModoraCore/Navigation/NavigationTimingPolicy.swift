/// 宿主可按窗口选择展示时机。无窗口的普通 Swift 调用不依赖系统生命周期。
public enum NavigationTimingPolicy: Equatable, Sendable {
    /// 保留冷启动兼容性，连接后即可展示，后台不缓存请求。
    case automatic
    /// 仅在前台活跃时展示。等待期间仅保存最后一个请求，不提前创建页面。
    case whenActive
}

extension ModoraManager {
    func permitsNavigation(_ binding: SceneBinding, _ phase: SceneActivationState) -> Bool {
        switch binding {
        case .unconnected: return true
        case .disconnected: return false
        case .connected:
            return configuration.navigation.timing == .automatic
                ? !phase.isBackground : phase.isActive
        }
    }

    /// 打开、路由、返回共用一格等待位。请求在执行时再次校验来源，不能让旧页面覆盖新页面。
    func deferNavigation(_ command: OperationCommand) {
        guard configuration.navigation.timing == .whenActive, !isPaused,
            sceneConnectionState.isConnected,
            lifecycle.scene?.attachment === requestedSceneContext?.attachment
        else {
            return
        }
        // 先完整移交等待位，再释放旧订阅。旧回调捕获对象的析构可能同步取消新请求或重置会话，
        // 此时取消入口必须能找到新等待者，且清理后不能把它重新写回。
        let previous = pendingRequest
        let previousCommand = pendingNavigation
        pendingRequest = scheduler.running
        pendingSource = commandSource
        pendingNavigation = command
        pendingRequest?.deferUntilActive(in: self)
        if previous !== pendingRequest { previous?.reject(RequestFailure.replaced) }
        withExtendedLifetime(previousCommand) {}
    }

    /// 在目录更新前检查路由提供者和实际目的地。重新启用不能复活已卸载的请求。
    func discardNavigation(affectedBy victims: Set<ModuleDescriptor.ID>) {
        commandReview?.invalidate(victims)
        switch pendingNavigation {
        case .open(let item):
            if victims.contains(item.id) {
                pendingNavigation = nil
            }
        case .route(let route, let source):
            let type = Swift.type(of: route)
            guard let descriptor = try? catalog.routes.lookup(type).get(),
                !victims.contains(descriptor.registration.id),
                descriptor.source.map(victims.contains) != true,
                source.map({
                    acceptsRouter($0.token, generation: $0.generation)
                }) != false
            else {
                pendingNavigation = nil
                return
            }
        case .back: pendingNavigation = nil
        default: break
        }
    }
}
