#if !MODORA_COCOAPODS
import ModoraRegistry
#endif

/// 供宏展开代码调用。记录协议元类型后返回底层注册器需要的类指针。
public func modoraSubAppType<T: SubApplication>(
    _ type: T.Type,
    event: (any SystemEventHandling.Type)?,
    launch: (any ApplicationLaunchRegistration.Type)?
) -> AnyClass {
    RegisteredModuleTypes.shared.remember(ModuleDescriptor(app: type, event: event, launch: launch))
    return modoraRegisteredType(type)
}

/// 泛型约束在宏展开处校验服务协议，避免误用子应用协议而静默注册。
public func modoraBizType<T: BizModule>(
    _ type: T.Type,
    event: (any SystemEventHandling.Type)?,
    launch: (any ApplicationLaunchRegistration.Type)?
) -> AnyClass {
    RegisteredModuleTypes.shared.remember(
        ModuleDescriptor(service: type, event: event, launch: launch)
    )
    return modoraRegisteredType(type)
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
