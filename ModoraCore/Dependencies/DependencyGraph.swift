/// 记录真实注入关系。工厂声明者可能晚于消费者创建，甚至没有实例。
/// 模块边和工厂边都需要参与反向查找，不能只按创建顺序逆序销毁。
package struct DependencyGraph {
    package typealias ID = ModuleDescriptor.ID
    package private(set) var providers: [ID: Set<ID>] = [:]
    package private(set) var consumers: [ID: Set<ID>] = [:]

    mutating func record(_ id: ID, dependencies: Set<ID>) {
        remove(id)
        providers[id] = dependencies
        for provider in dependencies {
            consumers[provider, default: []].insert(id)
        }
    }

    /// 只移除当前消费者的出边。没有实例的工厂仍可能被其他消费者使用。
    package mutating func remove(_ id: ID) {
        for provider in providers.removeValue(forKey: id) ?? [] {
            consumers[provider]?.remove(id)
            if consumers[provider]?.isEmpty == true {
                consumers[provider] = nil
            }
        }
    }

    /// 结果包含起点自身。保留集合沿提供者方向扩展，级联卸载沿使用者方向扩展。
    package func transitiveProviders(of roots: Set<ID>) -> Set<ID> {
        reachable(from: roots, along: providers)
    }

    package func transitiveConsumers(of roots: Set<ID>) -> Set<ID> {
        reachable(from: roots, along: consumers)
    }

    private func reachable(from roots: Set<ID>, along adjacency: [ID: Set<ID>]) -> Set<ID> {
        var visited = roots
        var stack = Array(roots)
        while let id = stack.popLast() {
            for next in adjacency[id] ?? [] where visited.insert(next).inserted {
                stack.append(next)
            }
        }
        return visited
    }

    /// 先访问所有存活的消费者，再释放提供者。显式栈避免长链递归。
    /// 纯工厂环不要求递归构造，允许存在。组内按逆创建顺序稳定打破环，组外仍需先释放消费者。
    package func releaseOrder(_ live: [ModuleDescriptor]) -> [ModuleDescriptor] {
        guard !consumers.isEmpty else {
            return live.reversed()
        }
        let entries = Dictionary(
            uniqueKeysWithValues: live.map {
                ($0.id, $0)
            }
        )
        let rank = Dictionary(
            uniqueKeysWithValues: live.enumerated().map {
                ($1.id, $0)
            }
        )
        // 两遍迭代遍历得到强连通分量。第一遍沿提供者边记录完成顺序。
        var seen = Set<ID>(), finish: [ID] = []
        for item in live where !seen.contains(item.id) {
            var stack = [(item.id, false)]
            while let (id, done) = stack.popLast() {
                if done {
                    finish.append(id)
                    continue
                }
                guard seen.insert(id).inserted else {
                    continue
                }
                stack.append((id, true))
                for next in (providers[id] ?? []).filter({
                    entries[$0] != nil
                }).sorted(by: {
                    rank[$0, default: 0] < rank[$1, default: 0]
                }) {
                    stack.append((next, false))
                }
            }
        }
        // 第二遍沿反向边遍历，一个连通组只处理一次。对无依赖的模块保持逆创建顺序。
        seen.removeAll(keepingCapacity: true)
        var result: [ModuleDescriptor] = []
        for root in finish.reversed() where !seen.contains(root) {
            var stack = [root], group: [ModuleDescriptor] = []
            while let id = stack.popLast() {
                guard let item = entries[id], seen.insert(id).inserted else {
                    continue
                }
                group.append(item)
                stack.append(contentsOf: consumers[id] ?? [])
            }
            result += group.sorted {
                rank[$0.id, default: 0] > rank[$1.id, default: 0]
            }
        }
        return result
    }
}
