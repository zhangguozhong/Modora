import Foundation

/// 一次发现的结果。类型已按身份去重，顺序由镜像布局决定。elapsed 单位为秒。
public struct TypeDiscoveryResult: Sendable {
    public internal(set) var types: [Any.Type] = []
    public internal(set) var issues: [String] = []
    public internal(set) var elapsed: TimeInterval = 0
}
