// SwiftPM 分别编译两个适配层，CocoaPods 把选中的适配层编入 Modora。
// 两种方式均从独立模块导出功能，让宿主只需导入自己的 UI 入口。
@_exported import ModoraCore
@_exported import ModoraModule
@_exported import ModoraRouter
@_exported import ModoraService

#if canImport(UIKit)
import UIKit

// 即使组件没有注入属性，也需要在调用方持有 VC 或 UIView 期间保护所属模块和服务。
extension UIKit.UIView: ModoraRouter.RouteScopeObject {}
extension UIKit.UIViewController: ModoraRouter.RouteScopeObject {}

/// 供业务视图协议继承的 UIKit 类型契约。
///
/// 例如订单模块可以公开 `OrderCardDisplaying: UIViewContract`，由内部的 UILabel
/// 或其他 UIView 子类实现。调用方持有 `any OrderCardDisplaying` 即可在主执行器上
/// 调用业务方法，也可以直接传给 `addSubview(_:)`，无需向下转型。
///
/// 该约束只检查实现类型。若通过路由返回视图，仍需单独声明路由和构建方法。
/// 租约由 UIKit 适配层与独立作用域管理，继承协议不会额外持有视图。
@MainActor
public protocol UIViewContract: AnyObject where Self: UIView {}

/// 供业务控制器协议继承的 UIKit 类型契约。
///
/// 例如详情模块可以公开 `OrderDetailDisplaying: UIViewControllerContract`，
/// 并将 `any OrderDetailDisplaying` 作为 TypedRoute 的输出。调用方取得实例后，
/// 可以先配置业务数据，再交给自己的导航栈或容器。具体控制器类型留在实现模块内。
///
/// 编译器要求实现者为 UIViewController 或其子类。仅持有一个控制器的普通对象
/// 无法遵循该契约。协议本身不会触发导航，也不要求使用框架的默认容器。
@MainActor
public protocol UIViewControllerContract: AnyObject where Self: UIViewController {}
#endif
