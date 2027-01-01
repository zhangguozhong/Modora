@_exported import ModoraPresentation
@_exported import ModoraCore

/// 注册没有页面的业务服务。宏只生成元数据，实际构造延迟到首次注入或显式启动。
@attached(peer, names: prefixed(__modoraEntry_))
@attached(member, names: named(registrationName), named(modoraInject), named(modoraRoutes))
public macro BizModule() = #externalMacro(module: "ModoraMacros", type: "BizModuleMacro")

/// 声明子应用。宏在同一文件生成注册项和展示名，不要求宿主维护入口表。
@attached(peer, names: prefixed(__modoraEntry_))
@attached(member, names: named(registrationName), named(modoraInject))
@attached(extension, names: named(modoraRoutes))
public macro SubApp() = #externalMacro(module: "ModoraMacros", type: "SubAppMacro")

extension ModoraManager: ModuleOperations {
    /// 业务模块也可仅由依赖注入按需启动。显式启动不切换当前页面，不写入返回历史。
    public func start<M: BizModule>(_ type: M.Type) {
        guard acceptsInput else {
            return
        }
        guard let item = modulesByID[ObjectIdentifier(type)] else {
            reportError(.moduleNotFound(type))
            return
        }
        enqueue(.start(item))
    }
    /// 打开本容器已登记的入口。调用只提交请求，页面在依赖准备成功后切换。
    public func open(_ item: ModuleDescriptor) {
        guard acceptsInput else {
            return
        }
        guard let local = modulesByID[item.id] else {
            reportError(.moduleNotFound(item.type))
            return
        }
        enqueue(.open(local))
    }
}

/// 供宏展开代码调用。记录协议元类型后返回底层注册器需要的类指针。
public func modoraSubAppType<T: SubApplication>(
    _ type: T.Type,
    event: (any SystemEventHandling.Type)?,
    launch: (any ApplicationLaunchRegistration.Type)?
) -> AnyClass {
    RegisteredModuleTypes.shared.remember(
        ModuleInstaller.descriptor(type, app: type, event: event, launch: launch)
    )
    return type
}

/// 泛型约束在宏展开处校验服务协议，避免误用子应用协议而静默注册。
public func modoraBizType<T: BizModule>(
    _ type: T.Type,
    event: (any SystemEventHandling.Type)?,
    launch: (any ApplicationLaunchRegistration.Type)?
) -> AnyClass {
    RegisteredModuleTypes.shared.remember(
        ModuleInstaller.descriptor(type, event: event, launch: launch)
    )
    return type
}

/// 宏展开时由编译器选择重载。没有订阅能力的类型直接返回 nil，避免运行时逐类扫描协议表。
public func modoraEventCapability<T>(_ type: T.Type) -> (any SystemEventHandling.Type)? {
    nil
}

public func modoraEventCapability<T: SystemEventHandling>(
    _ type: T.Type
) -> (any SystemEventHandling.Type)? {
    type
}

public func modoraLaunchCapability<T>(_ type: T.Type) -> (any ApplicationLaunchRegistration.Type)? {
    nil
}

public func modoraLaunchCapability<T: ApplicationLaunchRegistration>(
    _ type: T.Type
) -> (any ApplicationLaunchRegistration.Type)? {
    type
}

extension ModoraManager {
    /// 返回注册快照，包含已停用但仍可重新启用的入口。
    public var subApps: [ModuleDescriptor] {
        registeredSubApps
    }
    public var bizModules: [ModuleDescriptor] {
        registeredBizModules
    }
}
