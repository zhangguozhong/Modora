import ModoraCore
import Foundation

/// 由 @RouteProvider 生成静态路由表。值类型本身无需继承 NSObject，也不持有窗口状态。
@MainActor
public protocol RouteProviding: ModoraRegistrationSource {
    /// 允许旧业务继续声明 SubApplication.Type，注册时统一验证其子应用身份。
    associatedtype Owner = any ApplicationEntry.Type
    static var modoraOwner: Owner? {
        get
    }
    static func modoraDestinations(for owner: any ApplicationModule.Type) -> [ModuleDestination]
}

/// 注册器只接受类元类型。每种提供者共用一个轻量适配类型，每组只占一条 Mach-O 记录。
/// 只保留旧版描述与卸载标识。执行器直接调用静态方法，不实例化此类或发送模块回调。
private final class RouteGroup<P: RouteProviding>: ApplicationModule, ModoraRegistrationSource,
    RegistrationIdentity
{
    nonisolated static var declaration: Any.Type { P.self }
    @MainActor
    static var modoraRegistration: ModoraRegistration {
        ModoraRegistration(
            ModuleDescriptor(type: Self.self, route: P.self, install: RouterInstaller.install)
        )
    }
    nonisolated static var registrationName: String {
        String(describing: P.self)
    }

    static var retentionPolicy: ModuleRetentionPolicy {
        .afterExit
    }
}

public extension RouteProviding {
    @MainActor
    static var modoraRegistration: ModoraRegistration {
        RouteGroup<Self>.modoraRegistration
    }
}

public extension ModuleDescriptor {
    /// 手动描述与自动注册共享相同类型身份，路由组不参与实例、服务和事件注册。
    var routeProvider: (any RouteProviding.Type)? {
        routeSource as? any RouteProviding.Type
    }
}

/// 编译器在展开处验证提供者遵循协议。这里只返回类型，构建页面时才执行 @Route 方法。
public func modoraRouteType<P: RouteProviding>(_ type: P.Type) -> AnyClass {
    RouteGroup<P>.self
}

/// 页面构建阶段的上下文。只在本次同步构建中解析依赖，页面后续跳转可单独保存 router。
@MainActor
public struct RouteContext {
    public let router: ModuleRouter
    package let services: InjectionContext
    private weak var instance: (any ApplicationModule)?

    package init(router: ModuleRouter, services: InjectionContext, module: (any ApplicationModule)?)
    {
        self.router = router
        self.services = services
        instance = module
    }

    /// 获取已经完成注入的所属子应用，独立路由不绑定子应用。
    public func application<A: ApplicationEntry>(_ type: A.Type) throws -> A {
        guard services.lookup != nil else {
            throw ModoraError.injectionEnded
        }
        guard let app = instance as? A else {
            throw ModoraError.moduleNotFound(type)
        }
        return app
    }

    public func resolve<T>(_ type: T.Type) throws -> T {
        try services.resolve(type)
    }

    /// 为随页面创建的 ViewModel 或嵌套对象注入依赖。直接返回的页面由框架自动绑定。
    public func bind<T: ServiceInjectable>(_ value: T) throws -> T {
        try services.bind(value)
    }

    /// 在路由现有事务里构造嵌套模型。同步登记依赖，外层事务统一等待准备和回滚。
    public func make<T>(_ build: () throws -> T) throws -> T {
        guard services.lookup != nil, !services.executingAction else {
            throw ModoraError.injectionEnded
        }
        let value = try services.checkedBuild(build)
        try services.finishConstruction(value)
        return value
    }

    /// 页面切换、会话重置以及构建失败都会调用清理动作。
    public func onRelease(_ action: @escaping @MainActor () -> Void) throws {
        try services.onRelease(action)
    }
}
