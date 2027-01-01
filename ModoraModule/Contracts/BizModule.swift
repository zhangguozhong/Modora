import ModoraCore

/// 使用 @BizModule 进行自动发现。服务不声明页面，不接收进入、退出事件。
public protocol BizModule: ApplicationModule, ModoraRegistrationSource {}

public extension BizModule {
    @MainActor
    static var modoraRegistration: ModoraRegistration {
        ModoraRegistration(ModuleInstaller.descriptor(Self.self))
    }
}
