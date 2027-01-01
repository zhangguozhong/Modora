/// 业务模块与子应用共用的生命周期。注册阶段只读取静态契约，不创建实例。
/// 每个管理器独立分配实例，注入与生命周期回调统一在主执行器执行。
@MainActor
public protocol ApplicationModule: AnyObject {
    init()
    static var launchPolicy: ModuleLaunchPolicy {
        get
    }

    func moduleDidCreate()
    func moduleWillDestroy()
    func synchronizeLifecycle(_ state: LifecycleSnapshot)

    /// 仅用于显示和诊断，服务及路由始终使用类型身份作为索引。
    nonisolated static var registrationName: String {
        get
    }
    static var retentionPolicy: ModuleRetentionPolicy {
        get
    }
    static var lifetime: ModuleLifetime {
        get
    }

    /// 由当前模块声明、无需构造模块即可解析的独立服务工厂。
    static var factories: [ServiceFactory] {
        get
    }

    /// 模块实例本身遵循的服务协议，按实际解析的类型建立依赖图。
    static var provides: [Any.Type] {
        get
    }

    /// 只能在注入期间解析服务或登记清理操作。注入失败将回滚本次初始化。
    func inject(_ context: InjectionContext) throws

    /// 自动绑定先于手动 inject 执行。旧模块通过默认空实现保留原有行为。
    func modoraInject(_ context: InjectionContext) throws

    /// 依赖准备完毕后执行。遇到取消时应尽快停止，避免阻塞后续命令。
    func prepare() async throws

    /// 返回可选的日志详情。回调发出的新命令进入队列，避免递归修改状态。
    func handle(_ event: ModuleLifecycleEvent) -> String
}

public extension ApplicationModule {
    static var launchPolicy: ModuleLaunchPolicy {
        .onDemand
    }

    func moduleDidCreate() {}

    func moduleWillDestroy() {}

    func synchronizeLifecycle(_ state: LifecycleSnapshot) {}
    nonisolated static var registrationName: String {
        String(describing: Self.self)
    }
    static var retentionPolicy: ModuleRetentionPolicy {
        .memoryPressure
    }
    static var lifetime: ModuleLifetime {
        .session
    }
    static var factories: [ServiceFactory] {
        []
    }
    static var provides: [Any.Type] {
        []
    }

    func modoraInject(_ context: InjectionContext) throws {}
    func inject(_ context: InjectionContext) throws {}

    func prepare() async throws {}

    func handle(_ event: ModuleLifecycleEvent) -> String {
        ""
    }
}
