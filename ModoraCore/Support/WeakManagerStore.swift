/// 所有登记和枚举都由应用上下文在主执行器执行。对象身份去重，释放后不保留窗口。
/// 广播获取独立的强引用快照，回调中创建新窗口不会改变本次遍历范围。
@MainActor
package final class WeakManagerStore {
    private struct Slot {
        weak var owner: ModoraManager?
    }
    private var slots: [Slot] = []

    package func add(_ owner: ModoraManager) {
        slots.removeAll {
            $0.owner == nil
        }
        guard
            !slots.contains(where: {
                $0.owner === owner
            })
        else {
            return
        }
        slots.append(Slot(owner: owner))
    }
    var allObjects: [ModoraManager] {
        slots.removeAll {
            $0.owner == nil
        }
        return slots.compactMap(\.owner)
    }
}
