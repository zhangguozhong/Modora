import Contracts
import ModoraService

@Service
final class Cache {}

/// 调用方只依赖契约。使用时才从当前窗口解析实例，没有注册头像扩展时允许为空。
@MainActor
public final class Profile {
    public init() {}

    @Injected
    public var login: any Contracts.Login

    @ModoraService.OptionalInjected
    public var avatar: (any Contracts.Avatar)?

    @LazyInjected(Contracts.Login.self)
    public var deferred
}
