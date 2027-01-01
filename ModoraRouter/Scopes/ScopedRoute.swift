import ModoraCore

extension ModoraManager {
    /// 显式管理独立路由结果的存活期。常规 UIView、VC 或已有租约包装器仍可直接使用 resolve。
    public func resolveScoped<R: TypedRoute>(_ route: R) async throws -> ScopedValue<R.Output> {
        var retained: ScopeLease?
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
