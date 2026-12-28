import Foundation

/// 路由组等内部适配类型通过此协议还原业务声明，避免把编译器生成的包装类当作注册身份。
package protocol RegistrationIdentity {
    static var declaration: Any.Type { get }
}

/// 一次发现的结果。类型已按身份去重，顺序由镜像布局决定。elapsed 单位为秒。
public struct TypeDiscoveryResult: Sendable {
    /// 按需生成宿主验证清单。反射名只供相同构建的一致性检查，不作为业务缓存键。
    public var registrationNames: [String] {
        types.map { type in
            let declaration = (type as? any RegistrationIdentity.Type)?.declaration ?? type
            return String(reflecting: declaration)
        }.sorted()
    }
    public internal(set) var types: [Any.Type] = []
    public internal(set) var issues: [String] = []
    public internal(set) var elapsed: TimeInterval = 0
}
