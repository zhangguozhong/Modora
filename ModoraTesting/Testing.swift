@_exported import ModoraCore
import Foundation

/// 只记录展示凭据，不保留页面、路由参数或业务依赖。可直接用于普通 Swift 测试与 Preview。
@MainActor
public final class NavigationRecorder: ModuleNavigator {
    /// 返回只记录已恢复的身份，不保存源页面。
    public private(set) var returned: [UUID] = []
    public private(set) var tokens: [UUID] = []
    public private(set) var cleared: [UUID] = []
    public init() {}
    public func navigate(_ change: ModuleNavigation) {
        switch change {
        case .open(let page): tokens.append(page.token)
        case .back(let page):
            tokens.append(page.token)
            returned.append(page.token)
        case .clear(let token): cleared.append(token)
        }
    }
}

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

/// 只保存值类型历史，避免观察器本身延长模块和错误对象的寿命。
@MainActor
public final class TestRecorder {
    public private(set) var transactions: [DiagnosticEvent.Phase] = []
    public private(set) var requests: [RequestEvent] = []
    public private(set) var modules: [(ModuleLifecycleEvent, String)] = []
    public private(set) var lifecycle: [LifecycleSnapshot] = []
    public init(_ manager: ModoraManager) {
        let diagnostic = manager.onDiagnosticEvent
        let request = manager.onRequestEvent
        manager.onDiagnosticEvent = { [weak self] event in
            self?.transactions.append(event.phase)
            diagnostic?(event)
        }
        manager.onRequestEvent = { [weak self] event in
            self?.requests.append(event)
            request?(event)
        }
        manager.moduleObserver = { [weak self] event, name in self?.modules.append((event, name)) }
        lifecycle.append(manager.lifecycleSnapshot)
        manager.lifecycleObserver = { [weak self] state in self?.lifecycle.append(state) }
    }
}

public extension ModoraManager {
    /// 先排空析构线程提交的批量回收，再检查外部作用域。只返回数量，不保留被测对象。
    func outstandingScopesForTesting() async -> Int {
        await waitUntilIdle()
        return resourceScopes.count
    }
}

/// 按调用顺序记录值。为避免延长页面寿命，建议记录业务标识或枚举，完成断言后及时 reset。
@MainActor
public final class CallbackRecorder<Value> {
    public private(set) var values: [Value] = []
    public init() {}
    public func record(_ value: Value) { values.append(value) }
    public func reset() { values.removeAll() }
}
