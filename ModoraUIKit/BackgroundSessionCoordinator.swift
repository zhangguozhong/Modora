import Foundation

/// 一次唤醒对应一个批次，同一批次的多个系统回调合并等待。
/// 业务接管成功只表示会话已恢复，系统回调须等 URLSession 完成事件派发。
@MainActor
final class BackgroundSessionCoordinator {
    private final class Batch {
        let id = UUID()
        var completions: [() -> Void] = []
    }
    private var batches: [String: Batch] = [:]

    func begin(
        _ identifier: String,
        completion: @escaping () -> Void,
        restore: (@escaping (Bool) -> Void) -> Void
    ) -> UUID {
        if let current = batches[identifier] {
            current.completions.append(completion)
            return current.id
        }
        let batch = Batch()
        batch.completions.append(completion)
        batches[identifier] = batch
        let id = batch.id
        restore { [weak self] accepted in
            if !accepted {
                self?.finish(identifier, batch: id)
            }
        }
        return id
    }

    func finish(_ identifier: String, batch: UUID?) {
        guard let current = batches[identifier], batch == nil || current.id == batch else {
            return
        }
        // 先移除再回调，允许回调中重入并立即建立同名新批次。
        batches[identifier] = nil
        for callback in current.completions {
            callback()
        }
    }
}
