import Foundation

/// 一个窗口只绑定一个管理器。标识由宿主提供，UIKit 使用系统会话标识。
public struct SceneContext: Equatable, Sendable {
    public let id: String
    public init(id: String = UUID().uuidString) {
        self.id = id
    }

    /// 同一系统会话可多次连接。连接归属按本次创建的凭据校验，业务相等性仍按会话判断。
    package final class Attachment: Sendable {}
    let attachment = Attachment()
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }
}
