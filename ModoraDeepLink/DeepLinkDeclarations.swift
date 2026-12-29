@_exported import ModoraRouter

/// 结构体直接声明链接，或标记 @DeepLinkProvider 中的静态方法。
/// aliases 的键为 Swift 参数名，值为外部协议字段名。没有声明的字段不会自动开放。
@attached(peer, names: prefixed(__modoraLinks_), prefixed(__modoraEntry_))
public macro DeepLink(_ paths: String..., aliases: [String: String] = [:]) =
    #externalMacro(module: "ModoraMacros", type: "DeepLinkMacro")

/// 每个提供者只有一条发现记录。所有路径共享提供者，不生成逐方法注册项。
@attached(peer, names: prefixed(__modoraLinks_), prefixed(__modoraEntry_))
public macro DeepLinkProvider() =
    #externalMacro(module: "ModoraMacros", type: "DeepLinkProviderMacro")

public struct DeepLinkDescriptor {
    let pattern: String
    let keys: Set<String>?
    let make: @MainActor (DeepLinkParameters) throws -> any ModuleRoute

    /// 仅由映射声明构造。函数在来源、路径和字段校验通过之后才会执行。
    public init(
        _ pattern: String,
        keys: Set<String>?,
        make: @escaping @MainActor (DeepLinkParameters) throws -> any ModuleRoute
    ) {
        self.pattern = pattern
        self.keys = keys
        self.make = make
    }
}

public protocol DeepLinkProviding {
    static var declaration: Any.Type { get }
    @MainActor
    static var deepLinks: [DeepLinkDescriptor] { get }
}

/// 适配值类型与类表注册。清单比较使用业务声明的类型，避免暴露宏生成的私有名字。
private final class LinkGroup<P: DeepLinkProviding>: DeepLinkProviding, RegistrationIdentity {
    static var declaration: Any.Type { P.declaration }
    @MainActor
    static var deepLinks: [DeepLinkDescriptor] { P.deepLinks }
}

public func modoraDeepLinkType<P: DeepLinkProviding>(_ type: P.Type) -> AnyClass {
    LinkGroup<P>.self
}

/// 限制在解析之前生效，单位为 UTF-8 字节。默认值面向短链接，宿主可按公开协议缩小边界。
public struct DeepLinkPolicy {
    public var maximumBytes = 8192
    public var maximumSegments = 64
    public var maximumQueryItems = 128
    public var maximumFieldBytes = 2048
    public var rejectUnexpectedFields = true
    /// 按原始声明而不是生成的类名筛选，支持为不同来源建立独立目录。
    public var includes: ((Any.Type) -> Bool)?
    public init() {}
}
