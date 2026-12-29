import Foundation

/// 只转换一个已经解码的字段。转换应当无副作用，不能再次执行百分号解码。
public protocol DeepLinkDecodable {
    static func decodeDeepLinkValue(_ value: String) throws -> Self
}

public extension DeepLinkDecodable where Self: LosslessStringConvertible {
    static func decodeDeepLinkValue(_ value: String) throws -> Self {
        guard let decoded = Self(value) else { throw DeepLinkError.invalidParameter }
        return decoded
    }
}

extension String: DeepLinkDecodable {}
extension Int: DeepLinkDecodable {}
extension Int8: DeepLinkDecodable {}
extension Int16: DeepLinkDecodable {}
extension Int32: DeepLinkDecodable {}
extension Int64: DeepLinkDecodable {}
extension UInt: DeepLinkDecodable {}
extension UInt8: DeepLinkDecodable {}
extension UInt16: DeepLinkDecodable {}
extension UInt32: DeepLinkDecodable {}
extension UInt64: DeepLinkDecodable {}
extension Bool: DeepLinkDecodable {}
extension Float: DeepLinkDecodable {
    public static func decodeDeepLinkValue(_ value: String) throws -> Float {
        guard let result = Float(value), result.isFinite else {
            throw DeepLinkError.invalidParameter
        }
        return result
    }
}
extension Double: DeepLinkDecodable {
    public static func decodeDeepLinkValue(_ value: String) throws -> Double {
        guard let result = Double(value), result.isFinite else {
            throw DeepLinkError.invalidParameter
        }
        return result
    }
}
extension UUID: DeepLinkDecodable {
    public static func decodeDeepLinkValue(_ value: String) throws -> UUID {
        guard let result = UUID(uuidString: value) else { throw DeepLinkError.invalidParameter }
        return result
    }
}

/// 区分缺失和非法。字段值不写入错误、快照或日志。
public enum DeepLinkParameterError: Error, Equatable {
    case missing(String)
    case malformed(String)
    case unexpected
    case limitExceeded
}

public extension DeepLinkParameters {
    func decode<T: DeepLinkDecodable>(_ type: T.Type, forKey key: String) throws -> T {
        guard let raw = self[key] else { throw DeepLinkParameterError.missing(key) }
        do { return try T.decodeDeepLinkValue(raw) } catch {
            throw DeepLinkParameterError.malformed(key)
        }
    }
    /// 业务枚举只需声明可转换的 RawValue，无需在契约层导入链接模块。
    func decode<T: RawRepresentable>(_ type: T.Type, forKey key: String) throws -> T
    where T.RawValue: DeepLinkDecodable {
        let raw = try decode(T.RawValue.self, forKey: key)
        guard let value = T(rawValue: raw) else { throw DeepLinkParameterError.malformed(key) }
        return value
    }
    func decode<T: RawRepresentable & DeepLinkDecodable>(
        _ type: T.Type,
        forKey key: String
    ) throws -> T where T.RawValue: DeepLinkDecodable {
        guard let raw = self[key] else { throw DeepLinkParameterError.missing(key) }
        do { return try T.decodeDeepLinkValue(raw) } catch {
            throw DeepLinkParameterError.malformed(key)
        }
    }
}
