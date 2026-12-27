import ModoraCore
import Foundation

/// 按类型身份分隔缓存。容器在导航开始时保存值副本，失败时可恢复缓存映射。
@MainActor
struct ServiceContainer {
    typealias Key = ObjectIdentifier
    var application: [Key: ServiceLease] = [:]
    var scene: [Key: Any] = [:]
    var session: [Key: Any] = [:]
    var modules: [Key: [Key: Any]] = [:]
}
