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
        let mapping: DeepLinkDescriptor
        func overlaps(_ other: Rule) -> Bool {
            parts.count == other.parts.count
                && zip(parts, other.parts).allSatisfy {
                    $0 == $1 || $0.hasPrefix(":") || $1.hasPrefix(":")
                }
        }
    }
    fileprivate let group = UUID()
    private let origins: Set<Origin>
    private let policy: DeepLinkPolicy
    // 固定路径直接查表。动态模板只扫描同段数的候选，初始化时拒绝所有交叉规则。
    private var fixed: [[String]: Rule] = [:]
    private var rules: [Int: [Rule]] = [:]

    /// 旧的显式 mappings 列表仍表示白名单，不能再自动混入其他模块。
    public init(origins: [String], mappings: [any DeepLinkMapping.Type]? = nil) throws {
        try self.init(origins: origins, policy: DeepLinkPolicy(), mappings: mappings)
    }

    public init(
        origins: [String],
        policy: DeepLinkPolicy,
        mappings: [any DeepLinkMapping.Type]? = nil
    ) throws {
        self.policy = policy
        self.origins = try Set(
            origins.map {
                guard let parts = URLComponents(string: $0), parts.query == nil,
                    parts.path.isEmpty || parts.path == "/"
                else { throw DeepLinkError.invalidOrigin }
                return try Origin(parts)
            }
        )
        guard !self.origins.isEmpty else { throw DeepLinkError.invalidOrigin }
        let discovered = mappings == nil ? ModoraTypeRegistry.types() : []
        let legacy = mappings ?? discovered.compactMap { $0 as? any DeepLinkMapping.Type }
        var entries = legacy.filter { policy.includes?($0) ?? true }.map { type in
            DeepLinkDescriptor(type.pattern, keys: nil) { try type.route($0) }
        }
        for case let provider as any DeepLinkProviding.Type in discovered {
            if let filter = policy.includes, !filter(provider.declaration) { continue }
            entries += provider.deepLinks
        }
        for mapping in entries {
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
            if names.isEmpty {
                guard fixed[parts] == nil else { throw DeepLinkError.ambiguousPattern }
                fixed[parts] = rule
            } else {
                guard !fixed.values.contains(where: rule.overlaps) else {
                    throw DeepLinkError.ambiguousPattern
                }
                rules[parts.count, default: []].append(rule)
            }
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

    /// Foundation 可能在构造 URL 时修复无效的百分号。接收原始文本时先拒绝这类输入。
    public func route(forString text: String) throws -> any ModuleRoute {
        guard text.utf8.count <= policy.maximumBytes else {
            throw DeepLinkParameterError.limitExceeded
        }
        guard text.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DeepLinkError.invalidParameter
        }
        let bytes = Array(text.utf8)
        for i in bytes.indices where bytes[i] == 37 {
            guard i + 2 < bytes.count,
                bytes[(i + 1)...(i + 2)].allSatisfy({ Character(UnicodeScalar($0)).isHexDigit })
            else {
                throw DeepLinkError.invalidParameter
            }
        }
        guard let url = URL(string: text) else { throw DeepLinkError.invalidOrigin }
        return try route(for: url)
    }

    public func route(for url: URL) throws -> any ModuleRoute {
        guard url.absoluteString.utf8.count <= policy.maximumBytes else {
            throw DeepLinkParameterError.limitExceeded
        }
        guard url.baseURL == nil,
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            try origins.contains(Origin(parts))
        else { throw DeepLinkError.forbiddenOrigin }
        let segments = try Self.segments(parts.percentEncodedPath)
        guard segments.count <= policy.maximumSegments,
            segments.allSatisfy({ $0.utf8.count <= policy.maximumFieldBytes })
        else {
            throw DeepLinkParameterError.limitExceeded
        }
        for rule in fixed[segments].map({ [$0] }) ?? rules[segments.count] ?? [] {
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
            // 对已经编码的字段先分隔再解码。queryItems 会把无效 UTF-8 键替换或丢弃。
            let query = parts.percentEncodedQuery ?? ""
            let fields =
                query.isEmpty
                ? []
                : query.split(
                    separator: "&",
                    omittingEmptySubsequences: false
                )
            guard fields.count <= policy.maximumQueryItems else {
                throw DeepLinkParameterError.limitExceeded
            }
            for field in fields where !field.isEmpty || fields.count > 1 {
                let pair = field.split(
                    separator: "=",
                    maxSplits: 1,
                    omittingEmptySubsequences: false
                )
                guard pair.count == 2, let key = String(pair[0]).removingPercentEncoding,
                    let raw = String(pair[1]).removingPercentEncoding,
                    !key.isEmpty, key.rangeOfCharacter(from: .controlCharacters) == nil,
                    raw.rangeOfCharacter(from: .controlCharacters) == nil,
                    parameters.values[key] == nil
                else { throw DeepLinkError.invalidParameter }
                guard max(key.utf8.count, raw.utf8.count) <= policy.maximumFieldBytes else {
                    throw DeepLinkParameterError.limitExceeded
                }
                parameters.values[key] = raw
            }
            if let keys = rule.mapping.keys, policy.rejectUnexpectedFields,
                !Set(parameters.values.keys).isSubset(of: keys)
            {
                throw DeepLinkParameterError.unexpected
            }
            return try rule.mapping.make(parameters)

        }
        throw DeepLinkError.noMatch
    }
}

public extension ModoraManager {
    @discardableResult
    func open(_ url: URL, using resolver: DeepLinkResolver) async throws -> UUID {
        try Task.checkCancellation()
        guard acceptsInput else { throw ModoraError.injectionEnded }
        let request = NavigationRequest(
            self,
            route: try resolver.route(for: url),
            sourceGroup: resolver.group
        )
        do { return try await request.value() } catch {
            request.cancel()
            throw error
        }
    }
}

/// 只有业务明确选择导出的路由才可以生成外部 URL。标准模板可从多个入站别名中选一个。
/// 参数使用外部字段名；不传可选字段时直接省略该键。不要将密钥、闭包或服务对象放入参数。
public protocol DeepLinkExportable: ModuleRoute {
    static var canonicalPath: String { get }
    var linkParameters: [String: String] { get }
}

public extension DeepLinkResolver {
    /// 仅允许已注册、已通过来源过滤的模板。多来源配置必须显式选择，不根据集合顺序猜测。
    /// 编码后复用现有解析器校验上限、字段类型和业务转换；映射函数应当是无副作用的纯转换。
    func url<R: DeepLinkExportable>(for route: R, origin: String? = nil) throws -> URL {
        var components = URLComponents()
        if let origin {
            guard let candidate = URLComponents(string: origin), candidate.query == nil,
                candidate.path.isEmpty || candidate.path == "/",
                try origins.contains(Origin(candidate))
            else { throw DeepLinkError.forbiddenOrigin }
            components = candidate
        } else {
            guard origins.count == 1, let first = origins.first else {
                throw DeepLinkError.invalidOrigin
            }
            components.scheme = first.scheme
            components.host = first.host
            components.port = first.port
        }
        let template = R.canonicalPath
        let pieces = try Self.segments(template)
        guard
            let rule = (fixed[pieces].map { [$0] } ?? rules[pieces.count] ?? []).first(where: {
                $0.mapping.pattern == template
            })
        else { throw DeepLinkError.noMatch }
        var fields = route.linkParameters
        if let keys = rule.mapping.keys, !Set(fields.keys).isSubset(of: keys) {
            throw DeepLinkParameterError.unexpected
        }
        // RFC 3986 非保留字符外一律编码。加号、百分号与分隔符不能改变查询结构。
        let safe = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
        )
        func encode(_ value: String) throws -> String {
            guard value.utf8.count <= policy.maximumFieldBytes else {
                throw DeepLinkParameterError.limitExceeded
            }
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: safe) else {
                throw DeepLinkError.invalidParameter
            }
            return encoded
        }
        let path = try pieces.map { part -> String in
            if !part.hasPrefix(":") { return try encode(part) }
            guard let raw = fields.removeValue(forKey: String(part.dropFirst())), !raw.isEmpty,
                raw != ".", raw != "..", !raw.contains("/"), !raw.contains("\\")
            else { throw DeepLinkError.invalidPath }
            return try encode(raw)
        }
        components.percentEncodedPath = "/" + path.joined(separator: "/")
        guard fields.count <= policy.maximumQueryItems else {
            throw DeepLinkParameterError.limitExceeded
        }
        if !fields.isEmpty {
            components.percentEncodedQuery = try fields.sorted { $0.key < $1.key }.map {
                try encode($0.key) + "=" + encode($0.value)
            }.joined(separator: "&")
        }
        guard let url = components.url, let decoded = try self.route(for: url) as? R,
            decoded.linkParameters == route.linkParameters
        else { throw DeepLinkError.invalidParameter }
        return url
    }
}
