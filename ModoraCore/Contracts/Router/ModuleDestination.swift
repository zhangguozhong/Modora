import Foundation

/// 以泛型绑定模块、请求和页面类型，注册阶段仅保存构建闭包。
@MainActor
public struct ModuleDestination {
    package let key: Any.Type
    // 入口种类只由请求类型决定，在建表时判定一次，避免每次查询或打开都做协议转换。
    package let isAction: Bool
    /// 宏生成的 Action 已由编译器约束为 Void。手写闭包仍需在执行副作用前检查。
    package let outputType: Any.Type
    package let actionServices: [Any.Type]
    package let owner: ObjectIdentifier
    // 旧 destinations 只取路由器，按需生成上下文，避免为未使用注入的页面分配服务作用域。
    package let render:
        ((any ApplicationModule)?, any ModuleRoute, ModuleRouter, () -> InjectionContext) throws ->
            Any

    /// 只有参数列表中没有上下文的路由才会由宏选用此入口。返回类型和依赖仍在注册时检查，
    /// 带有 requiredServices 的操作即使不接收上下文，也必须走普通准备流程。
    package private(set) var directAction: ((any ModuleRoute) throws -> Any)?
    package let install: @MainActor (CapabilityStore) -> Void

    /// Core 只携带展示所需的元数据与已擦除的渲染函数，具体请求和输出约束在 Router 中验证。
    package init(
        key: Any.Type,
        owner: Any.Type,
        output: Any.Type,
        services: [Any.Type]?,
        install: @escaping @MainActor (CapabilityStore) -> Void,
        direct: ((any ModuleRoute) throws -> Any)? = nil,
        render:
            @escaping (
                (any ApplicationModule)?, any ModuleRoute, ModuleRouter, () -> InjectionContext
            ) throws -> Any
    ) {
        self.key = key
        self.owner = ObjectIdentifier(owner)
        self.outputType = output
        self.isAction = services != nil
        self.actionServices = services ?? []
        self.install = install
        self.directAction = isAction && actionServices.isEmpty && output == Void.self ? direct : nil
        self.render = render
    }
}
