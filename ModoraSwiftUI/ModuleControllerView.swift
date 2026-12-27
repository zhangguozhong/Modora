#if canImport(UIKit)
import SwiftUI
import UIKit

/// 把现有 UIKit 控制器适配为模块页面。创建和后续状态刷新分开处理。
public struct ModuleControllerView: UIViewControllerRepresentable {
    private let make: () -> UIViewController
    private let update: (UIViewController) -> Void
    public init(
        make: @escaping () -> UIViewController,
        update: @escaping (UIViewController) -> Void = { _ in
        }
    ) {
        self.make = make
        self.update = update
    }

    public func makeUIViewController(context: Context) -> UIViewController {
        make()
    }

    public func updateUIViewController(_ controller: UIViewController, context: Context) {
        update(controller)
    }
}
#endif
