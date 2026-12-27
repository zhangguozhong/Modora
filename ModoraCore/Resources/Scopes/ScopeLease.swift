import Foundation
import ObjectiveC

/// 身份绑定只由主执行器变更。析构时不触碰 UIKit，把已提交作用域的标识交给线程安全队列。
package final class ScopeLease {
    package let id: UUID
    private var coordinator: ScopeReleaseCoordinator?
    @MainActor
    private static var key: UInt8 = 0
    @MainActor
    private weak var root: AnyObject?

    package init(id: UUID) {
        self.id = id
    }

    @MainActor
    package func commit(to coordinator: ScopeReleaseCoordinator) {
        self.coordinator = coordinator
    }

    @MainActor
    package func attach(_ object: AnyObject) throws {
        guard objc_getAssociatedObject(object, &Self.key) == nil else {
            throw ModoraError.alreadyBound(Swift.type(of: object))
        }
        root = object
        objc_setAssociatedObject(object, &Self.key, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    @MainActor
    package func invalidate() {
        coordinator = nil
        // 不能删除后来由其它窗口建立的关联。
        if let root, objc_getAssociatedObject(root, &Self.key) as? ScopeLease === self {
            objc_setAssociatedObject(root, &Self.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        root = nil
    }

    deinit {
        coordinator?.submit(id)
    }
}
