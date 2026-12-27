#if canImport(UIKit)
import UIKit
import Combine

/// 原生 UIKit 容器。订阅页面的发布值，不需要 SwiftUI 或 UIHostingController。
/// 一个控制器只能挂到一个父控制器，请为不同窗口创建独立的管理器。
@MainActor
public final class ModuleHostController: UIViewController {
    public let modora: ModoraManager
    private var observation: AnyCancellable?
    private weak var displayed: UIViewController?

    public init(_ modora: ModoraManager) {
        self.modora = modora
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        // 发布发生在赋值之前，直接使用参数可避免读到前一页。订阅时也会收到当前值。
        observation = modora.pageChanges.sink { [weak self] page in
            self?.display(page as? UIViewController)
        }
    }

    private func display(_ next: UIViewController?) {
        guard displayed !== next else {
            return
        }
        if let old = displayed {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
            displayed = nil
        }
        guard let child = next, child !== self, child.parent == nil else {
            return
        }
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
        displayed = child
    }
}
#endif
