import Foundation

/// 业务端应按枚举和关联值判断原因。中文描述只用于日志与界面，不作为控制流条件。
public enum ModoraError: LocalizedError {
    case discoveryFailed(String)
    case moduleNotFound(Any.Type)
    case moduleDisabled(Any.Type)
    case notNavigable(Any.Type)
    case circularDependency([Any.Type])
    case missingService(module: Any.Type, service: Any.Type)
    case duplicateService(Any.Type)
    case invalidService(Any.Type)
    case serviceInitializing(Any.Type)
    case alreadyBound(Any.Type)
    case injectionEnded
    case lifetimeMismatch(module: Any.Type, service: Any.Type)
    case duplicateRoute(Any.Type)
    case routeNotFound(Any.Type)
    case invalidDestination(module: Any.Type, route: Any.Type)
    case navigationRejected(module: Any.Type, route: Any.Type?)
    case navigationLimitExceeded(Int)
    case initializationFailed(module: Any.Type, underlying: Error)
    case routeFailed(route: Any.Type, underlying: Error)
    case unloadRejected(module: Any.Type, consumer: Any.Type)
    case destructionRejected(module: Any.Type, consumer: Any.Type)

    public var errorDescription: String? {
        switch self {
        case let .discoveryFailed(detail): return "扫描注册记录失败 · \(detail)"
        case let .moduleNotFound(type): return "模块未注册 · \(type)"
        case let .moduleDisabled(type): return "模块已卸载 · \(type)"
        case let .notNavigable(type): return "业务模块没有导航入口 · \(type)"
        case let .circularDependency(path):
            return "循环依赖 · "
                + path.map {
                    String(describing: $0)
                }.joined(separator: " → ")
        case let .missingService(module, service): return "\(module) 缺少服务 \(service)"
        case let .duplicateService(type): return "重复服务 · \(type)"
        case let .invalidService(type): return "服务实现不符合 \(type)"
        case let .serviceInitializing(type): return "共享服务正在其他窗口初始化，请稍后重试 · \(type)"
        case let .alreadyBound(type): return "服务属性已绑定到其他作用域 · \(type)"
        case .injectionEnded: return "注入已结束"
        case let .lifetimeMismatch(module, service): return "\(module) 不能跨会话依赖 \(service)"
        case let .duplicateRoute(type): return "重复路由 · \(type)"
        case let .routeNotFound(type): return "路由未注册 · \(type)"
        case let .invalidDestination(module, route): return "路由 \(route) 与模块 \(module) 不匹配"
        case let .navigationRejected(module, route):
            if let route {
                return "路由被拦截 · \(route)"
            }
            return "模块入口被拦截 · \(module)"
        case let .navigationLimitExceeded(limit): return "连续导航超过限制 · \(limit)"
        case let .initializationFailed(module, error):
            return "\(module) 初始化失败 · \(error.localizedDescription)"
        case let .routeFailed(route, error):
            return "路由 \(route) 构建失败 · \(error.localizedDescription)"
        case let .unloadRejected(module, consumer), let .destructionRejected(module, consumer):
            return "请先销毁依赖 \(module) 的 \(consumer)"
        }
    }
}
