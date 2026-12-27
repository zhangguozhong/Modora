import Foundation

/// 页面范围内的路由入口。容器会丢弃已失效页面发出的请求。
@MainActor
public struct ModuleRouter {
    // 页面、导航快照和注入属性共享同一个不可变入口。复制路由器时只传递一个引用，
    // 避免重复复制两个 UUID 和创建弱引用存储，窗口本身仍由宿主持有。
    private final class Endpoint {
        weak var manager: ModoraManager?
        let token: UUID
        let generation: UUID

        init(manager: ModoraManager, token: UUID, generation: UUID) {
            self.manager = manager
            self.token = token
            self.generation = generation
        }
    }

    private let endpoint: Endpoint

    package init(manager: ModoraManager, token: UUID, generation: UUID) {
        endpoint = Endpoint(manager: manager, token: token, generation: generation)
    }

    package var manager: ModoraManager? {
        endpoint.manager
    }
    package var token: UUID {
        endpoint.token
    }
    package var generation: UUID {
        endpoint.generation
    }
}
