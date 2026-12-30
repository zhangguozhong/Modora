import ModoraCore
import Foundation

/// 按类型身份分隔缓存。容器在导航开始时保存值副本，失败时可恢复缓存映射。
@MainActor
struct ServiceContainer {
    typealias Key = ObjectIdentifier
    /// 快照与缓存使用同一个代次。注销意图先于异步清理生效，旧快照不得向新会话交付。
    var generation: UUID
    var application: [Key: ServiceLease] = [:]
    var scene: [Key: Any] = [:]
    var session: [Key: Any] = [:]
    var modules: [Key: [Key: Any]] = [:]
}
