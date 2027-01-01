/// 这个 Target 没有注册项，也无需导入框架。接口可以由主应用、独立实现库或测试替身提供。
public protocol Login: AnyObject {
    var name: String { get }
}

public protocol Avatar {}
