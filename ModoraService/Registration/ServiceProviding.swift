import ModoraCore

/// 独立服务只提供构造描述，不参与模块启动、页面导航和生命周期分发。
public protocol ServiceProviding: AnyObject, ModoraRegistrationSource {
    @MainActor
    static var modoraFactory: ServiceFactory {
        get
    }
}

public extension ServiceProviding {
    @MainActor
    static var modoraRegistration: ModoraRegistration {
        ModoraRegistration {
            Self.modoraFactory
        }
    }
}
