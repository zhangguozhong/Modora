@_exported import ModoraCore
import Foundation

@MainActor
public struct TestEnvironment {
    fileprivate var excluded = Set<ObjectIdentifier>()
    fileprivate var replacements: [ObjectIdentifier: ServiceFactory] = [:]
    public var configuration = ModoraConfiguration()
    /// 默认每个测试独立。仅在需要复现同一应用的多个窗口时显式共享。
    public var applicationContext: ApplicationContext?
    /// 按声明身份过滤。路由提供者的适配类型会还原为原始声明。
    public mutating func disable(_ type: Any.Type) { excluded.insert(ObjectIdentifier(type)) }
    /// 由服务产品构建工厂，测试基础库不依赖 Service 的实现和缓存策略。
    public mutating func override(_ factory: ServiceFactory) {
        var copy = factory
        copy.overridesRegistration = true
        replacements[ObjectIdentifier(factory.type)] = copy
    }
}

public extension ModoraManager {
    /// 每次创建独立的应用上下文，避免跨测试共享应用级实例或改写进程快照。
    static func testing(
        types: [Any.Type]? = nil,
        navigator: (any ModuleNavigator)? = nil,
        configure: (inout TestEnvironment) -> Void = { _ in }
    ) -> ModoraManager {
        var environment = TestEnvironment()
        configure(&environment)
        let selected = (types ?? ModoraTypeRegistry.types()).filter { type in
            if environment.excluded.contains(ObjectIdentifier(type)) { return false }
            guard !environment.excluded.isEmpty,
                let source = type as? any ModoraRegistrationSource.Type,
                let route = source.modoraRegistration.descriptor?.routeSource
            else { return true }
            return !environment.excluded.contains(ObjectIdentifier(route))
        }
        let context = environment.applicationContext ?? ApplicationContext()
        let services = Array(environment.replacements.values)
        if let navigator {
            return ModoraManager(
                types: selected,
                services: services,
                configuration: environment.configuration,
                applicationContext: context,
                navigator: navigator
            )
        }
        return ModoraManager(
            types: selected,
            services: services,
            configuration: environment.configuration,
            applicationContext: context
        )
    }

    /// 无论断言或操作是否抛错都清理窗口。外部不响应取消的任务仍须业务自行结束。
    static func withTestManager<T>(
        types: [Any.Type]? = nil,
        configure: (inout TestEnvironment) -> Void = { _ in },
        perform: @MainActor (ModoraManager) async throws -> T
    ) async rethrows -> T {
        let manager = testing(types: types, configure: configure)
        do {
            let result = try await perform(manager)
            manager.destroyAllInstances()
            await manager.waitUntilIdle()
            return result
        } catch {
            manager.destroyAllInstances()
            await manager.waitUntilIdle()
            throw error
        }
    }
}

public extension ModoraManager {
    /// 先排空析构线程提交的批量回收，再检查外部作用域。只返回数量，不保留被测对象。
    func outstandingScopesForTesting() async -> Int {
        await waitUntilIdle()
        return resourceScopes.count
    }
}
