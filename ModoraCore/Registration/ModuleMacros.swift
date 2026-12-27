#if !MODORA_COCOAPODS
@_exported import ModoraRegistry
#endif
import Foundation

/// 注册没有页面的业务服务。宏只生成元数据，实际构造延迟到首次注入或显式启动。
@attached(peer, names: prefixed(__modoraEntry_))
@attached(member, names: named(registrationName), named(modoraInject), named(modoraRoutes))
public macro BizModule() = #externalMacro(module: "ModoraMacros", type: "BizModuleMacro")

/// 声明子应用。宏在同一文件生成注册项和展示名，不要求宿主维护入口表。
@attached(peer, names: prefixed(__modoraEntry_))
@attached(member, names: named(registrationName), named(modoraInject))
@attached(extension, names: named(modoraRoutes))
public macro SubApp() = #externalMacro(module: "ModoraMacros", type: "SubAppMacro")

/// 使用 enum + static func 或原有 struct 方法声明一组独立路由，或通过参数将整组路由挂到已有子应用。
@attached(peer, names: prefixed(__modoraEntry_))
@attached(member, names: named(modoraOwner))
@attached(memberAttribute)
@attached(extension, conformances: RouteProviding, names: named(modoraDestinations))
public macro RouteProvider(_ owner: (any SubApplication.Type)? = nil) =
    #externalMacro(module: "ModoraMacros", type: "RouteProviderMacro")

/// 标识同步页面构建方法。方法可以抛错，首个参数为具体请求，后续可接收 RouteContext 或 ModuleRouter。
@attached(peer)
public macro Route() = #externalMacro(module: "ModoraMacros", type: "RouteMacro")

/// 为页面和 ViewModel 生成属性绑定代码，无需运行时遍历属性。
@attached(member, names: named(modoraInject))
@attached(extension, conformances: ServiceInjectable)
public macro Injectable() = #externalMacro(module: "ModoraMacros", type: "InjectableMacro")

/// 自动注册无参 final class。需要自定义构造器或依赖参数时使用 ServiceFactory。
@attached(peer, names: prefixed(__modoraEntry_))
@attached(extension, conformances: ServiceProviding, names: named(modoraFactory))
public macro Service(_ contract: Any.Type? = nil, scope: ServiceScope = .session) =
    #externalMacro(module: "ModoraMacros", type: "ServiceMacro")
