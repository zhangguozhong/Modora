/// 按提交顺序处理命令。读游标使出队均摊 O(1)，消费后立即清空槽位以释放路由参数。
/// 作废操作只过滤未处理的命令，避免生命周期回调重入时破坏当前执行位置。
package struct FIFOQueue<Element> {
    package init() {}
    private var storage: [Element?] = []
    private var head = 0
    var count: Int {
        storage.count - head
    }
    var last: Element? {
        storage.last ?? nil
    }

    package mutating func append(_ value: Element) {
        storage.append(value)
    }

    package mutating func popFirst() -> Element? {
        guard head < storage.count else {
            return nil
        }
        let next = storage[head]
        storage[head] = nil
        head += 1
        if head == storage.count {
            storage.removeAll(keepingCapacity: true)
            head = 0
        } else if head >= storage.count - head {
            storage.removeFirst(head)
            head = 0
        }
        return next
    }

    // 只在有实际转场的窗口内查找可独立处理的命令，跳过的导航保持原有位置与取消句柄。
    mutating func popReady(_ accepts: (Element) -> Bool) -> Element? {
        for i in head..<storage.count {
            guard let item = storage[i], accepts(item) else { continue }
            if i == head { return popFirst() }
            return storage.remove(at: i)
        }
        return nil
    }
    package mutating func removeAll(where shouldRemove: (Element) -> Bool) {
        storage = storage[head...].filter { value in
            guard let value else {
                return false
            }
            return !shouldRemove(value)
        }
        head = 0
    }
}
