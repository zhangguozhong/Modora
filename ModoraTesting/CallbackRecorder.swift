/// 按调用顺序记录值。为避免延长页面寿命，建议记录业务标识或枚举，完成断言后及时 reset。
@MainActor
public final class CallbackRecorder<Value> {
    public private(set) var values: [Value] = []
    public init() {}
    public func record(_ value: Value) { values.append(value) }
    public func reset() { values.removeAll() }
}
