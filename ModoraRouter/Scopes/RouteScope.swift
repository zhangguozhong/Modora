import ModoraCore

/// 只有显式选择跟随实例生命周期的对象才关联租约，避免给共享的字符串、数字等对象附加状态。
/// UIKit 适配层统一声明 UIView、UIViewController 的遵循，业务子类不需要重复声明。
public protocol RouteScopeObject: AnyObject {}

/// 值类型无法使用对象关联。UI 适配层把租约放入返回值的存储中，最后一个副本消失时触发回收。
/// 返回值必须保持原类型；租约不持有管理器、页面及服务。
@MainActor
public protocol RouteScopeRetaining {
    func retainingRouteScope(_ lifetime: AnyObject, router: ModuleRouter) -> Self
}
