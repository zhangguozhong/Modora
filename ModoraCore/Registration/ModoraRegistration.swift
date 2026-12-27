import Foundation
/// 声明所属包负责生成记录。业务通过 BizModule、SubApplication、RouteProviding
/// 或 ServiceProviding 获得默认实现，无需自行安装功能或维护注册列表。
public protocol ModoraRegistrationSource {
    @MainActor
    static var modoraRegistration: ModoraRegistration {
        get
    }
}

/// 注册记录只携带元类型或延迟工厂。这里不创建业务实例，也不保存窗口对象。
public struct ModoraRegistration {
    package let descriptor: ModuleDescriptor?
    package let factory: (@MainActor () -> ServiceFactory)?
    package init(_ descriptor: ModuleDescriptor) {
        self.descriptor = descriptor
        factory = nil
    }
    package init(factory: @escaping @MainActor () -> ServiceFactory) {
        descriptor = nil
        self.factory = factory
    }
}
