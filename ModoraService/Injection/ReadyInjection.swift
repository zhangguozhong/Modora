import Foundation
import ModoraCore

/// 普通对象的服务来源。在主执行器同步构造时固定管理器，不向派生任务转发窗口身份。
/// 属性保存弱窗口凭据，不保存服务、事务、页面或整个管理器。
@MainActor
final class ReadyInjection {
    static var current: ReadyInjection?
    weak var manager: ModoraManager?
    let generation: UUID

    enum Access { case ready, application, window }
    static var application: ReadyInjection?
    private static var insideSharedFactory = false
    private var initializedWrapper = false
    // 只在同步窗口闭包中记录本次读取过的应用服务身份，避免每次交付都扫描全部缓存。
    private var sharedResults = Set<ObjectIdentifier>()
    static var source: ReadyInjection? {
        guard !insideSharedFactory else { return nil }
        current?.initializedWrapper = true
        return current ?? application
    }

    /// 只标记在本窗口构造期间使用包装器的根。业务直接返回已存在的应用共享服务时，
    /// 它仍由应用缓存管理，不应被最先读取它的窗口独占。
    func recordRoot<T>(_ value: T, in manager: ModoraManager) throws {
        defer { sharedResults.removeAll() }
        guard Swift.type(of: value as Any) is AnyClass else { return }
        let shared = sharedResults.contains(ObjectIdentifier(value as AnyObject))
        try ScopeLease.recordWindow(
            value,
            manager: manager,
            register: initializedWrapper && !shared
        )
    }

    /// 共享工厂通过 ServiceDependencies 显式取依赖。禁止借用发起请求的窗口或应用根，
    /// 否则同一工厂的结果会取决于哪一个页面先触发了缓存填充。
    static func buildShared<T>(_ build: () throws -> T) rethrows -> T {
        let previous = insideSharedFactory
        insideSharedFactory = true
        defer { insideSharedFactory = previous }
        return try InjectionContext.withoutConstruction(build)
    }

    let access: Access
    var onDemand: Bool { access != .ready }

    init(_ manager: ModoraManager, access: Access = .ready) {
        self.access = access
        self.manager = manager
        generation = manager.contextGeneration
    }

    /// 只有宿主安装的默认来源允许在首次显式绑定时交给同一管理器。
    /// 已指定窗口、撤销过的来源或异窗的对象永远不能自动改绑。
    func permitsExplicitBinding(to context: InjectionContext) -> Bool {
        access == .application && Self.application === self && manager != nil
            && manager === context.manager
    }

    /// 事务型包装器也必须遵守当前同步窗口边界。两种来源均不可从另一个窗口读缓存。
    static func permitsRead(from manager: ModoraManager?) -> Bool {
        (current == nil || current?.manager === manager)
            && (InjectionContext.constructingContext == nil
                || InjectionContext.constructingContext?.manager === manager)
    }

    var failure: Error?
    private var factories: [ObjectIdentifier: ServiceFactory.Identity] = [:]
    private var absent = Set<ObjectIdentifier>()

    /// 构造时记录工厂身份而非服务值。同步闭包结束前统一抛错，禁止交付半绑定结果。
    func register<T>(_ type: T.Type, optional: Bool = false) {
        guard !onDemand, failure == nil, let manager else { return }
        do {
            let _: T? = try manager.readyService(type, optional: optional)
            let key = ObjectIdentifier(type)
            if case .factory(let entry) = manager.catalog.services.entries[key] {
                factories[key] = entry.factory.identity
            } else {
                absent.insert(key)
            }
        } catch { failure = error }
    }

    func resolve<T>(_ type: T.Type, optional: Bool = false) throws -> T? {
        guard let manager,
            access == .application
                || (manager.contextGeneration == generation && Self.permitsRead(from: manager)),
            manager.acceptsInput,
            !manager.isDisconnected
        else { throw ModoraError.injectionEnded }
        if let failure { throw failure }
        let key = ObjectIdentifier(type)
        let value: T?
        if onDemand {
            try authorize(type)
            value = try manager.resolveOnDemand(type, optional: optional) {
                try self.authorize(type)
            }
            try authorize(type)
        } else {
            if optional && absent.contains(key) { return nil }
            guard case .factory(let entry) = manager.catalog.services.entries[key],
                factories[key] === entry.factory.identity
            else { throw ModoraError.injectionEnded }
            value = try manager.readyService(type, optional: optional)
        }
        if Self.current === self, let value, Swift.type(of: value as Any) is AnyClass,
            manager.serviceContainer.application[key]?.entry.value as AnyObject? === value
                as AnyObject
        {
            sharedResults.insert(ObjectIdentifier(value as AnyObject))
        }
        return value
    }
}

public extension ModoraManager {
    /// 显式指定本次构造使用的默认窗口。不会替换进程级容器，也不会传播到派生任务。
    /// 仅支持已经通过 service 或其他事务准备好的独立缓存。页面作用域、延迟服务、
    /// 模块提供者和需要等待的依赖请使用 make，让它们参与完整的事务。
    func withReadyInjection<T>(_ build: () throws -> T) throws -> T {
        guard InjectionContext.constructingContext == nil, acceptsInput, !isDisconnected,
            scheduler.permitsCacheRead, currentOperation == nil
        else {
            throw ModoraError.injectionEnded
        }
        let environment = ReadyInjection(self)
        let previous = ReadyInjection.current
        ReadyInjection.current = environment
        defer { ReadyInjection.current = previous }
        var delivered = false
        defer {
            // 构造抛错时，即便调用方提前保存了某个对象，也不能继续使用这批凭据。
            if !delivered { environment.failure = ModoraError.injectionEnded }
        }
        let value = try build()
        if let failure = environment.failure { throw failure }
        guard contextGeneration == environment.generation, acceptsInput else {
            throw ModoraError.injectionEnded
        }
        try environment.recordRoot(value, in: self)
        delivered = true
        return value
    }
}

/// 同步构造无法启动异步准备。调用方可改用 make 或在进入同步闭包前完成预热。
public enum InjectionError: Error {
    case notReady(Any.Type)
}

/// 单个属性的同步绑定状态。解析器可能同步回调业务工厂，必须在进入工厂之前占用属性。
/// 失败或清理后只允许显式事务重新绑定，不能自动采用另一个窗口的默认环境。
enum BindingState {
    case unbound
    case resolving
    case bound
    case invalidated

    mutating func begin(_ type: Any.Type) throws {
        switch self {
        case .unbound, .invalidated:
            self = .resolving
        case .resolving, .bound:
            throw ModoraError.alreadyBound(type)
        }
    }
}
