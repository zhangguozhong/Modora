import Foundation

/// 只描述已发现的模块。id 只在当前进程内有效，name 仅供显示。
public struct ModuleDescriptor: Identifiable {
    public private(set) var routeProvider: (any RouteProviding.Type)?

    init(group: any RouteRegistration.Type) {
        routeProvider = group.provider
        type = group
        subApplicationType = nil
        eventHandler = nil
        launchTask = nil
    }

    public let type: any ApplicationModule.Type
    // 在宏生成的泛型入口保存协议元类型，建表时无需对每个类反复做协议查询。
    let subApplicationType: (any SubApplication.Type)?
    let eventHandler: (any SystemEventHandling.Type)?
    let launchTask: (any ApplicationLaunchRegistration.Type)?
    init(
        app: any SubApplication.Type,
        event: (any SystemEventHandling.Type)?,
        launch: (any ApplicationLaunchRegistration.Type)?
    ) {
        eventHandler = event
        launchTask = launch
        type = app
        subApplicationType = app
    }

    init(
        service: any BizModule.Type,
        event: (any SystemEventHandling.Type)?,
        launch: (any ApplicationLaunchRegistration.Type)?
    ) {
        eventHandler = event
        launchTask = launch
        type = service
        subApplicationType = nil
    }

    public var id: ObjectIdentifier {
        ObjectIdentifier(type)
    }

    /// 服务和独立路由组都不属于子应用。
    public var isSubApp: Bool {
        subApplicationType != nil
    }

    @MainActor
    public var icon: String {
        subApplicationType?.icon ?? ""
    }
    public var name: String {
        type.registrationName
    }
}
