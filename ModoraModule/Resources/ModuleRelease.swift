import Foundation
import ModoraCore

extension ModoraManager {
    /// 先固定依赖逆序，一次性更新创建索引。运行中的事件仍由事件池负责延迟销毁。
    package func releaseBatch(_ ordered: [ModuleDescriptor]) {
        guard !ordered.isEmpty else {
            return
        }
        if ordered.count == storage.creationOrder.count {
            storage.creationOrder.removeAll(keepingCapacity: true)
        } else {
            let ids = Set(ordered.map(\.id))
            storage.creationOrder.removeAll {
                ids.contains($0.id)
            }
        }
        for item in ordered {
            releaseModuleInstance(item, preservingHistory: true, indexed: false)
        }
    }

    // 先退出页面、清理资源并发出销毁事件，再移除实例引用。保留历史时，返回操作会重新构造页面。
    package func releaseModuleInstance(
        _ item: ModuleDescriptor,
        preservingHistory: Bool = false,
        indexed: Bool = true
    ) {
        guard let instance = instances[item.id] else {
            return
        }
        if activeModuleID == item.id {
            presentationOperations?.exitModule(item)
            discardRetainedPages()
            history.removeAll()
        } else if !preservingHistory {
            history.removeAll {
                $0.0.id == item.id
            }
        }
        if canGoBack != !history.isEmpty {
            canGoBack = !history.isEmpty
        }
        // 在延迟清理或事件取消之前撤销，避免旧任务向同类型的新实例写入。
        let retiring = callbackOrigin(item.id)
        retireOrigin(item.id)
        events.cancel(item.id)
        moduleStates[item.id] = .destroying
        let actions = storage.cleanup.removeValue(forKey: item.id)
        let resources = serviceCache?.detach(item.id)
        events.pool.retire(item.id, graph: dependencies.graph, live: instances) { [weak self] in
            // 事件池可能在同类型模块重建后才执行清理。销毁回调不能借用新实例的身份。
            OperationOrigin.$current.withValue(retiring) {
                withExtendedLifetime(resources) {
                    actions?.release()
                    instance.moduleWillDestroy()
                    let detail = instance.handle(.destroy)
                    actions?.invalidate()
                    self?.appendLog(
                        for: item,
                        message: ModuleLifecycleEvent.destroy.rawValue
                            + (detail.isEmpty ? "" : " · " + detail)
                    )
                }
            }
        }
        storage.pinned.remove(item.id)
        reclamationTimer.forget(item.id)
        dependencies.remove(item.id)
        if indexed {
            storage.creationOrder.removeAll {
                $0.id == item.id
            }
        }

        instances[item.id] = nil
        moduleStates[item.id] = .destroyed
    }

    package func releaseInstance(_ item: ModuleDescriptor) {
        releaseModuleInstance(item)
    }
}
