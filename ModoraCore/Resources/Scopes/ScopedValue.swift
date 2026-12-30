/// 需要保留清理动作的普通值类型可显式持有此结果。复制只共享一份作用域。
/// 仅取出 value 不延长裸值的绑定，宿主应在使用期间保留 ScopedValue。
@MainActor
public struct ScopedValue<Value> {
    package init(value: Value, lease: ScopeLease) {
        self.value = value
        self.lease = lease
    }

    /// 租约提交后生效。重置、断开或依赖卸载完成后，旧值不得继续用于展示。
    public var isValid: Bool { lease.isValid }

    public let value: Value
    package let lease: ScopeLease
}
