@_exported import ModoraRouter
import Foundation

/// 外部入口必须显式遵循此协议并使用 @Registered。内部路由不会自动对 URL 开放。
/// 映射只负责无副作用的参数转换，权限与展示仍由原窗口的路由事务处理。
public protocol DeepLinkMapping {
    static var pattern: String { get }
    @MainActor
    static func route(_ parameters: DeepLinkParameters) throws -> any ModuleRoute
}

public enum DeepLinkError: Error, Equatable {
    case invalidOrigin, forbiddenOrigin, invalidPattern, ambiguousPattern, invalidPath
    case invalidParameter, noMatch
}

/// 路径与查询共享参数名。拒绝重名，避免不同解析器对同一链接取到不同值。
public struct DeepLinkParameters {
    fileprivate var values: [String: String] = [:]
    public subscript(_ key: String) -> String? { values[key] }
    public func value<T: LosslessStringConvertible>(_ key: String, as: T.Type = T.self) throws -> T
    {
        guard let raw = values[key], let value = T(raw) else {
            throw DeepLinkError.invalidParameter
        }
        return value
    }
}

/// 每个解析器对应一个宿主配置。不同可信来源需要不同权限时，应分别建立解析器。
@MainActor
public struct DeepLinkResolver {
    private struct Origin: Hashable {
        let scheme: String
        let host: String
        let port: Int?
        init(_ parts: URLComponents) throws {
            guard let scheme = parts.scheme, let host = parts.host, !host.isEmpty,
                parts.user == nil, parts.password == nil, parts.fragment == nil,
                parts.percentEncodedHost?.contains("%") == false
            else { throw DeepLinkError.invalidOrigin }
            self.scheme = scheme.lowercased()
            self.host = host.lowercased()
            port = parts.port
        }
    }
    private struct Rule {
        let parts: [String]
        let mapping: any DeepLinkMapping.Type
        func overlaps(_ other: Rule) -> Bool {
            parts.count == other.parts.count
                && zip(parts, other.parts).allSatisfy {
                    $0 == $1 || $0.hasPrefix(":") || $1.hasPrefix(":")
                }
        }
    }
    private let origins: Set<Origin>
    private var rules: [Int: [Rule]] = [:]

    public init(origins: [String], mappings: [any DeepLinkMapping.Type]? = nil) throws {
        self.origins = try Set(
            origins.map {
                guard let parts = URLComponents(string: $0), parts.query == nil,
                    parts.path.isEmpty || parts.path == "/"
                else { throw DeepLinkError.invalidOrigin }
                return try Origin(parts)
            }
        )
        guard !self.origins.isEmpty else { throw DeepLinkError.invalidOrigin }
        let declarations =
            mappings ?? ModoraTypeRegistry.types().compactMap { $0 as? any DeepLinkMapping.Type }
        for mapping in declarations {
            let pattern = mapping.pattern
            guard !pattern.contains("?"), !pattern.contains("#"), !pattern.contains("%") else {
                throw DeepLinkError.invalidPattern
            }
            let parts = try Self.segments(pattern)
            var names = Set<String>()
            for part in parts where part.hasPrefix(":") {
                guard part.count > 1, names.insert(String(part.dropFirst())).inserted else {
                    throw DeepLinkError.invalidPattern
                }
            }
            let rule = Rule(parts: parts, mapping: mapping)
            guard rules[parts.count]?.contains(where: rule.overlaps) != true else {
                throw DeepLinkError.ambiguousPattern
            }
            rules[parts.count, default: []].append(rule)
        }
    }

    /// 先分段再解码一次。禁止空段、路径穿越、编码后的斜线及控制字符。
    private static func segments(_ path: String) throws -> [String] {
        if path == "/" { return [] }
        guard path.hasPrefix("/") else { throw DeepLinkError.invalidPath }
        return try path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map {
            guard let decoded = String($0).removingPercentEncoding, !decoded.isEmpty,
                decoded != ".", decoded != "..", !decoded.contains("/"), !decoded.contains("\\"),
                decoded.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw DeepLinkError.invalidPath }
            return decoded
        }
    }

    public func route(for url: URL) throws -> any ModuleRoute {
        guard url.baseURL == nil,
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            try origins.contains(Origin(parts))
        else { throw DeepLinkError.forbiddenOrigin }
        let segments = try Self.segments(parts.percentEncodedPath)
        for rule in rules[segments.count] ?? [] {
            var parameters = DeepLinkParameters()
            var matches = true
            for (key, value) in zip(rule.parts, segments) {
                if key.hasPrefix(":") {
                    parameters.values[String(key.dropFirst())] = value
                } else if key != value {
                    matches = false
                    break
                }
            }
            guard matches else { continue }
            for item in parts.queryItems ?? [] {
                guard !item.name.isEmpty, let value = item.value,
                    parameters.values[item.name] == nil
                else {
                    throw DeepLinkError.invalidParameter
                }
                parameters.values[item.name] = value
            }
            return try rule.mapping.route(parameters)
        }
        throw DeepLinkError.noMatch
    }
}

public extension ModoraManager {
    @discardableResult
    func open(_ url: URL, using resolver: DeepLinkResolver) async throws -> UUID {
        try Task.checkCancellation()
        guard acceptsInput else { throw ModoraError.injectionEnded }
        return try await openAndWait(resolver.route(for: url))
    }
}
