/// 需要保留清理动作的普通值类型可显式持有此结果。复制只共享一份作用域。
/// 仅取出 value 不延长裸值的绑定，宿主应在使用期间保留 ScopedValue。
@MainActor
public struct ScopedValue<Value> {
    package init(value: Value, lease: ScopeLease) {
        self.value = value
        self.lease = lease
    }

    public let value: Value
    package let lease: ScopeLease
}
