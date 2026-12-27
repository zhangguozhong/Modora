/// 共享同步构建步骤。导航只在业务请求上下文时创建服务；独立结果的租约和操作的
/// 准备顺序仍由各自事务负责，不能为了探测依赖而提前调用业务方法。
@MainActor
enum RouteBuilder {
    static func render(
        _ destination: ModuleDestination,
        module: any ApplicationModule,
        route: any ModuleRoute,
        router: ModuleRouter,
        services: () -> InjectionContext
    ) throws -> Any {
        try destination.render(module, route, router) {
            RouteContext(router: router, services: services(), module: module)
        }
    }

    /// 必须保持惰性。未使用服务的普通首页不需要分配页面作用域。
    static func bind(_ value: Any, services: @autoclosure () -> InjectionContext) throws {
        if let target = value as? any ServiceInjectable {
            try target.modoraInject(services())
        }
    }
}
