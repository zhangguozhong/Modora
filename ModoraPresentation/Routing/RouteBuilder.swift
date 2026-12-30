import ModoraCore

/// 共享同步构建步骤。导航只在业务请求上下文时创建服务；独立结果的租约和操作的
/// 准备顺序仍由各自事务负责，不能为了探测依赖而提前调用业务方法。
@MainActor
package enum RouteBuilder {
    package static func render(
        _ destination: ModuleDestination,
        module: (any ApplicationModule)?,
        route: any ModuleRoute,
        router: ModuleRouter,
        services: () -> InjectionContext
    ) throws -> Any {
        try destination.render(module, route, router, services)
    }

}
