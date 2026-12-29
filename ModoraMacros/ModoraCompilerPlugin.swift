import SwiftCompilerPlugin
import SwiftSyntaxMacros

// 插件运行在编译宿主机上。这里列出宏实现，不维护任何业务模块列表。
@main
struct ModoraCompilerPlugin: CompilerPlugin {
    let providingMacros: [Macro.Type] = [
        ModoraRegistrationMacro.self, SubAppMacro.self, BizModuleMacro.self,
        ServiceMacro.self, RouteProviderMacro.self, RouteMacro.self, InjectableMacro.self,
        DeepLinkMacro.self, DeepLinkProviderMacro.self
    ]
}
