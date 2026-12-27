#if !MODORA_COCOAPODS
@_exported import ModoraRegistry
#endif
import Foundation

/// 注册没有页面的业务服务。宏只生成元数据，实际构造延迟到首次注入或显式启动。
@attached(peer, names: prefixed(__modoraEntry_))
@attached(member, names: named(registrationName))
public macro BizModule() = #externalMacro(module: "ModoraMacros", type: "BizModuleMacro")

/// 声明子应用。宏在同一文件生成注册项和展示名，不要求宿主维护入口表。
@attached(peer, names: prefixed(__modoraEntry_))
@attached(member, names: named(registrationName))
public macro SubApp() = #externalMacro(module: "ModoraMacros", type: "SubAppMacro")
