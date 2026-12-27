import Foundation
import MachO
#if compiler(<6.3) || MODORA_TEST_OBJC || MODORA_TEST_CLASSLIST
import ObjectiveC

/// 供宏跨模块继承的注册基类。只有直接子类才会被读取，业务代码无需手动继承。
open class ModoraRegistrationAnchor: NSObject {
    open class var registeredType: AnyClass? {
        nil
    }
}
#endif

/// 将非泛型的顶层 final class 注册到当前镜像，不要求实现子应用协议。
@attached(peer, names: prefixed(__modoraEntry_))
public macro Registered() = #externalMacro(module: "ModoraMacros", type: "ModoraRegistrationMacro")

/// 专用段的二进制记录。在 64 位平台上由八字节版本标记和八字节类型工厂指针组成。
public typealias ModoraRegistrationRecord = (UInt64, @convention(c) () -> AnyClass)

/// 宏生成的类型工厂通过此泛型入口返回元类型，不创建实例。
public func modoraRegisteredType<T: AnyObject>(_ type: T.Type) -> AnyClass {
    type
}
