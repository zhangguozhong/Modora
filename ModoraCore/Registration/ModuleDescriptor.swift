import Foundation

/// 只描述已发现的模块。id 只在当前进程内有效，name 仅供显示。
public struct ModuleDescriptor: Identifiable {
    /// 兼容原来的类型身份。独立路由仅用适配类型作为公开键，永远不加入实例创建计划。
    public let type: any ApplicationModule.Type
    package let routeSource: Any.Type?
    package let subApplicationType: (any ApplicationEntry.Type)?
    package let eventSource: Any.Type?
    package let launchTask: Any.Type?
    package let install: @MainActor (CapabilityStore) -> Void

    package init(
        type: any ApplicationModule.Type,
        app: (any ApplicationEntry.Type)? = nil,
        route: Any.Type? = nil,
        event: Any.Type? = nil,
        launch: Any.Type? = nil,
        install: @escaping @MainActor (CapabilityStore) -> Void
    ) {
        self.type = type
        subApplicationType = app
        routeSource = route
        eventSource = event
        launchTask = launch
        self.install = install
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
