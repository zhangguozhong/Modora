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

    /// 超时表示没有匹配的请求。主动停止与任务取消统一抛出 CancellationError。
    public enum WaitError: Error {
        case timedOut
    }

    /// 先匹配订阅期间已记录的请求，再等待未来事件。匹配不消耗历史，多个等待者互不抢占。
    /// timeout 以秒计。非正或非有限值只允许查询已有记录。谓词在主执行器同步执行。
    public func waitForRequest(
        timeout: TimeInterval,
        matching predicate: @escaping @MainActor (RequestEvent) -> Bool
    ) async throws -> RequestEvent {
        try Task.checkCancellation()
        let id = UUID()
        // 临时创建的记录器也必须活到续体结束。计时任务仅弱引用记录器，不能承担保活责任。
        defer { withExtendedLifetime(self) {} }
        // 在同一主执行器片段完成历史查询与登记，不在两者之间让出任务。
        let result: RequestEvent = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let event = requests.first(where: predicate) {
                    continuation.resume(returning: event)
                    return
                }
                guard hub != nil, !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let nanos = timeout * 1_000_000_000
                guard nanos > 0, nanos < Double(UInt64.max) else {
                    continuation.resume(throwing: WaitError.timedOut)
                    return
                }
                let timer = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(nanos)) } catch { return }
                    self?.finish(id, with: .failure(WaitError.timedOut))
                }
                waiters[id] = Waiter(matches: predicate, timer: timer, continuation: continuation)
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.finish(id, with: .failure(CancellationError())) }
        }
        // 调用方已取消时，即便事件比取消处理任务先到，也不再消费成功结果。
        try Task.checkCancellation()
        return result
    }

    private struct Waiter {
        let matches: @MainActor (RequestEvent) -> Bool
        let timer: Task<Void, Never>
        let continuation: CheckedContinuation<RequestEvent, Error>
    }
    private var waiters: [UUID: Waiter] = [:]

    /// 事件、超时、停止和取消竞争同一条记录。先移除再恢复，保证每条续体只结束一次。
    private func finish(_ id: UUID, with result: Result<RequestEvent, Error>) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.timer.cancel()
        waiter.continuation.resume(with: result)
    }

    private func recordRequest(_ event: RequestEvent) {
        requests.append(event)
        // 先让同一次投递的全部记录器和宿主收到事件，再执行可能重入、重置窗口的测试谓词。
        // 只捕获投递时的等待者身份。后续订阅者自行查询历史，不会被异步任务再次匹配。
        guard !waiters.isEmpty else { return }
        Task { @MainActor [weak self, ids = Array(waiters.keys)] in
            guard let self else { return }
            for id in ids where self.waiters[id]?.matches(event) == true {
                self.finish(id, with: .success(event))
            }
        }
    }

    private var hub: Hub?

    /// 同一管理器的多个记录器共享弱订阅列表，不占用或串联宿主的公开回调。
    /// 生命周期从当前快照开始，其他事件只记录订阅后的变化。
    public init(_ manager: ModoraManager) {
        let shared = manager.testSink as? Hub ?? Hub()
        hub = shared
        lifecycle.append(manager.lifecycleSnapshot)
        shared.prune()
        shared.entries.append(Entry(self))
        manager.testSink = shared
    }

    /// 停止接收新事件以及已排队但尚未投递的请求，保留历史供断言。可重复调用。
    public func stop() {
        let previous = hub
        hub = nil
        previous?.prune()
        for id in Array(waiters.keys) { finish(id, with: .failure(CancellationError())) }
    }

    private final class Entry {
        weak var owner: TestRecorder?
        init(_ owner: TestRecorder) {
            self.owner = owner
        }
    }

    /// 记录器强持有 Hub，反向只保存弱引用。析构不需要回到主线程注销。
    @MainActor
    private final class Hub: TestSink {
        var entries: [Entry] = []

        func prune() {
            entries.removeAll { $0.owner?.hub !== self }
        }

        private func each(_ record: (TestRecorder) -> Void) {
            prune()
            for entry in entries {
                if let owner = entry.owner {
                    record(owner)
                }
            }
        }

        func record(_ event: ModuleLifecycleEvent, _ name: String) {
            each { $0.modules.append((event, name)) }
        }

        func record(_ state: LifecycleSnapshot) {
            each { $0.lifecycle.append(state) }
        }

        func record(_ phase: DiagnosticEvent.Phase) {
            each { $0.transactions.append(phase) }
        }

        /// 数组使用写时复制。异步投递前再次核对订阅，既不保活记录器，也不补发给新订阅者。
        func delivery() -> @MainActor (RequestEvent) -> Void {
            { [weak self, entries] event in
                guard let self else { return }
                for entry in entries {
                    if let owner = entry.owner, owner.hub === self {
                        owner.recordRequest(event)
                    }
                }
            }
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

/// 按调用顺序记录值。为避免延长页面寿命，建议记录业务标识或枚举，完成断言后及时 reset。
@MainActor
public final class CallbackRecorder<Value> {
    public private(set) var values: [Value] = []
    public init() {}
    public func record(_ value: Value) { values.append(value) }
    public func reset() { values.removeAll() }
}
