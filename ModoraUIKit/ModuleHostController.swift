#if canImport(UIKit)
import UIKit
import Combine

/// 原生 UIKit 容器。订阅页面的发布值，不需要 SwiftUI 或 UIHostingController。
/// 适合在固定区域显示当前页面。若宿主已有导航器负责展示，请避免同时挂载同一个控制器。
/// 一个控制器只能挂到一个父控制器，请为不同窗口创建独立的管理器。
@MainActor
public final class ModuleHostController: UIViewController {
    public let modora: ModoraManager
    private var observation: AnyCancellable?
    private weak var displayed: UIViewController?

    /// 传入当前窗口持有的管理器。加载视图后才开始订阅，可接收挂载前已打开的页面。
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

    /// 按 UIKit 子控制器的移除和添加顺序切换页面。收到空值或非控制器内容时只移除旧页。
    /// 已属于其他父控制器的页面由原宿主管理，这里不会主动将它从其他容器中移出。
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
