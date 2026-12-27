import Foundation

/// 路由请求的类型就是路由键。请求参数放在具体类型中，不需要字符串路径。
public protocol ModuleRoute {}

/// 由契约模块声明返回类型。可以是能力协议、可选值或普通数据，调用方无需引用实现模块。
public protocol TypedRoute: ModuleRoute {
    associatedtype Output
}

/// 同步执行一次业务操作。只能通过 perform 调用，不发布页面也不增加返回历史。
public protocol ActionRoute: ModuleRoute {
    /// 仅在服务类型来自辅助函数、动态参数等宏不可见的路径时补充。直接 resolve 调用由宏收集。
    @MainActor
    static var requiredServices: [Any.Type] {
        get
    }
}

public extension ActionRoute {
    @MainActor
    static var requiredServices: [Any.Type] {
        []
    }
}

public extension ModuleDestination {
    // 宏先按请求类型选择重载，再把具体工厂结果传给返回的函数。
    // 分两步推断可避免返回类型不匹配时编译器自动退回到 Any 重载。
    @inlinable
    static func output<R: ModuleRoute>(for type: R.Type) -> (Any) -> Any {
        {
            $0
        }
    }

    @inlinable
    static func output<R: TypedRoute>(for type: R.Type) -> (R.Output) -> R.Output {
        {
            $0
        }
    }

    @inlinable
    static func output<R: ActionRoute>(for type: R.Type) -> (()) -> Void {
        {
            $0
        }
    }
}

public extension ModuleDestination {
    /// 编译器在展开处按协议选择零存储的校验器。普通请求保持原类型，避免先装箱为 Any 再传入闭包。
    struct UnconstrainedResult {
        @inlinable
        public func callAsFunction<T>(_ value: T) -> T {
            value
        }
    }

    /// 具体输出必须能直接赋给契约类型，保持 UIView 能力协议、可选值和 Void 的静态诊断。
    struct CheckedResult<Value> {
        @inlinable
        public func callAsFunction(_ value: Value) -> Value {
            value
        }
    }

    static func resultCheck<R: ModuleRoute>(for type: R.Type) -> UnconstrainedResult {
        .init()
    }
    static func resultCheck<R: TypedRoute>(for type: R.Type) -> CheckedResult<R.Output> {
        .init()
    }
    static func resultCheck<R: ActionRoute>(for type: R.Type) -> CheckedResult<Void> {
        .init()
    }
}
