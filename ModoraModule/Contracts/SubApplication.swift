import ModoraCore

/// 具备首页、窗口回调及自动装配能力的业务入口。
public protocol SubApplication: ApplicationEntry, SceneLifecycle, ModoraRegistrationSource {}

public extension SubApplication {
    static var modoraRoutes: [ModuleDestination] {
        []
    }

    static var icon: String {
        "square.stack.3d.up"
    }
    static var destinations: [ModuleDestination] {
        []
    }
}

/// 允许只声明参数路由的子应用。没有首页时激活模块但不产生页面内容。
public extension SubApplication where Home == Void {
    func home(_ router: ModuleRouter) {}
}

public extension SubApplication {
    @MainActor
    static var modoraRegistration: ModoraRegistration {
        ModoraRegistration(ModuleInstaller.descriptor(Self.self, app: Self.self))
    }
}
