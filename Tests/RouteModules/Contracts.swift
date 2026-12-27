import UIKit
import SwiftUI
import Modora

/// 契约模块只声明卡片能力。调用方可以直接将结果作为 UIView 嵌入布局。
public protocol CardDisplaying: UIViewContract {
    var label: String {
        get
    }
}

/// 控制器结果可直接访问 view，具体子类仅在实现模块中可见。
public protocol PageDisplaying: UIViewControllerContract {
    var label: String {
        get
    }
}
public struct CardRequest: TypedRoute {
    public typealias Output = any CardDisplaying
    public let release: @MainActor () -> Void
    public init(release: @escaping @MainActor () -> Void = {}) {
        self.release = release
    }
}
public struct PageRequest: TypedRoute {
    public typealias Output = any PageDisplaying
    public let release: @MainActor () -> Void
    public init(release: @escaping @MainActor () -> Void = {}) {
        self.release = release
    }
}
public struct BadgeRequest: TypedRoute {
    public typealias Output = AnyView
    public let release: @MainActor () -> Void
    public init(release: @escaping @MainActor () -> Void) {
        self.release = release
    }
}
