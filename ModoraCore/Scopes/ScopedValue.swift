/// 需要保留清理动作的普通值类型可显式持有此结果。复制只共享一份作用域。
/// 仅取出 value 不延长裸值的绑定，宿主应在使用期间保留 ScopedValue。
@MainActor
public struct ScopedValue<Value> {
    public let value: Value
    let lease: RouteLease
}

extension ModoraManager {
    /// 显式管理独立路由结果的存活期。常规 UIView、VC 或已有租约包装器仍可直接使用 resolve。
    public func resolveScoped<R: TypedRoute>(_ route: R) async throws -> ScopedValue<R.Output> {
        var retained: RouteLease?
        let executor = RouteCoordinator(
            manager: self,
            captureLease: {
                retained = $0
            }
        )
        let value = try await executor.requestResult(
            route,
            as: R.Output.self,
            source: nil,
            operation: .resolve
        )
        guard let retained else {
            throw ModoraError.injectionEnded
        }
        return ScopedValue(value: value, lease: retained)
    }
}
