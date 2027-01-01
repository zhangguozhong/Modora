import UIKit
import ModoraRouter
// 原有业务导航控制器。注册前直接沿用宿主行为。
final class AppNav: UINavigationController {
    weak var modora: ModoraManager?
    var afterPush: (() -> Void)?

    override func popToRootViewController(animated: Bool) -> [UIViewController]? {
        guard modora?.navigation.shouldPop(to: viewControllers.first, in: self) != false else {
            return nil
        }
        return super.popToRootViewController(animated: animated)
    }
    override func popToViewController(_ vc: UIViewController, animated: Bool) -> [UIViewController]?
    {
        guard modora?.navigation.shouldPop(to: vc, in: self) != false else { return nil }
        return super.popToViewController(vc, animated: animated)
    }
    override func pushViewController(_ vc: UIViewController, animated: Bool) {
        guard modora?.navigation.shouldPush(vc, in: self) != false else { return }
        super.pushViewController(vc, animated: animated)
        afterPush?()
    }
    override func popViewController(animated: Bool) -> UIViewController? {
        guard modora?.navigation.shouldPop(in: self) != false else { return nil }
        return super.popViewController(animated: animated)
    }
}
// 已有项目的代理，不主动转发 didShow。故意测试没有额外回调的场景。
@MainActor
final class HostDelegate: NSObject, UINavigationControllerDelegate {}
// 测试宿主交换系统方法，框架侧不做交换。异常分支均在 AppNav 校验之后。
@MainActor
enum SDK {
    static weak var nav: UINavigationController?
    static weak var candidate: UIViewController?
    static var kind = ""
    static var fired = 0
    static var latency = 0.45
    static func toggle() {
        let c = UINavigationController.self
        for (a, b) in [
            (
                #selector(UINavigationController.pushViewController(_:animated:)),
                #selector(UINavigationController.sdkPush(_:animated:))
            ),
            (
                #selector(UINavigationController.popViewController(animated:)),
                #selector(UINavigationController.sdkPop(animated:))
            )
        ] {
            method_exchangeImplementations(
                class_getInstanceMethod(c, a)!,
                class_getInstanceMethod(c, b)!
            )
        }
    }
}
extension UINavigationController {
    @objc
    dynamic func sdkPush(_ vc: UIViewController, animated: Bool) {
        guard self === SDK.nav else {
            sdkPush(vc, animated: animated)
            return
        }
        SDK.candidate = vc
        switch SDK.kind {
        case "drop": return
        case "redirect": sdkPush(UIViewController(), animated: false)
        case "delay", "cancel":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.43) {
                SDK.fired += 1
                self.sdkPush(vc, animated: false)
            }
        default: sdkPush(vc, animated: animated)
        }
    }
    @objc
    dynamic func sdkPop(animated: Bool) -> UIViewController? {
        guard self === SDK.nav else { return sdkPop(animated: animated) }
        switch SDK.kind {
        case "ignoreBack": return nil
        case "lateBack":
            DispatchQueue.main.asyncAfter(deadline: .now() + SDK.latency) {
                SDK.fired += 1
                _ = self.sdkPop(animated: false)
            }
            return nil
        default: return sdkPop(animated: animated)
        }
    }
}
