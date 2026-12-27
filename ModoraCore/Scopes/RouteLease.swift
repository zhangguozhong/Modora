import Foundation
import ObjectiveC

/// 身份绑定只由主执行器变更。析构时不触碰 UIKit，把已提交作用域的标识交给线程安全队列。
final class RouteLease {
    private let id: UUID
    private var coordinator: RouteReleaseCoordinator?
    @MainActor
    private static var key: UInt8 = 0
    @MainActor
    private weak var root: AnyObject?

    init(id: UUID) {
        self.id = id
    }

    @MainActor
    func commit(to coordinator: RouteReleaseCoordinator) {
        self.coordinator = coordinator
    }

    @MainActor
    func attach(_ object: AnyObject) throws {
        guard objc_getAssociatedObject(object, &Self.key) == nil else {
            throw ModoraError.alreadyBound(Swift.type(of: object))
        }
        root = object
        objc_setAssociatedObject(object, &Self.key, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    @MainActor
    func invalidate() {
        coordinator = nil
        // 不能删除后来由其它窗口建立的关联。
        if let root, objc_getAssociatedObject(root, &Self.key) as? RouteLease === self {
            objc_setAssociatedObject(root, &Self.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        root = nil
    }

    deinit {
        coordinator?.submit(id)
    }
}
