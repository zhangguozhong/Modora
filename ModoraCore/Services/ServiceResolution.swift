import Foundation

/// 业务创建的 Task 会继承任务局部值。只保留可撤销的窗口凭据，不能把一个永远为真的
/// 布尔值传给后续任务，也不能强持有整个事务及其服务快照。
@MainActor
package final class ServiceResolution {
    @TaskLocal
    package static var current: ServiceResolution?
    private weak var manager: ModoraManager?

    package init(_ manager: ModoraManager) {
        self.manager = manager
        manager.activePreparation = self
    }

    package func finish() {
        if manager?.activePreparation === self {
            manager?.activePreparation = nil
        }
        manager = nil
        waiting.removeAll()
    }

    private var waiting: [UUID: ModoraManager] = [:]

    /// 正常请求无需建图。只有 prepare 主动等待另一个窗口时才登记一条临时边。
    /// 并发子任务各有标识，结束一个请求不能提前删除另一个请求仍在使用的边。
    package static func beginWait(for target: ModoraManager, type: Any.Type) throws -> (() -> Void)?
    {
        guard let source = current, let owner = source.manager else {
            return nil
        }
        if target === owner {
            throw ModoraError.serviceInitializing(type)
        }
        var stack = [target]
        var visited = Set<ObjectIdentifier>()
        while let next = stack.popLast() {
            if next === owner {
                throw ModoraError.serviceInitializing(type)
            }
            guard visited.insert(ObjectIdentifier(next)).inserted,
                let active = next.activePreparation
            else {
                continue
            }
            stack.append(contentsOf: active.waiting.values)
        }
        let id = UUID()
        source.waiting[id] = target
        return { [weak source] in
            source?.waiting[id] = nil
        }
    }
}
