import Foundation
import ObjectiveC

/// 身份绑定只由主执行器变更。析构时不触碰 UIKit，把已提交作用域的标识交给线程安全队列。
package final class ScopeLease {
    package let id: UUID
    /// 准备中的租约尚未提交，但已经独占根对象。只有真正清理后才允许手写对象重新绑定。
    @MainActor
    private var ended = false
    private var coordinator: ScopeReleaseCoordinator?
    @MainActor
    private static var key: UInt8 = 0
    @MainActor
    private weak var root: AnyObject?

    /// 同步窗口没有页面租约，因此要单独记录窗口和会话身份。弱持有管理器及租约，
    /// 对象析构时关联记录随之销毁，不让记录本身延长任何窗口或页面的生命周期。
    @MainActor
    private final class Ownership {
        weak var manager: ModoraManager?
        weak var lease: ScopeLease?
        let generation: UUID
        let windowRoot: Bool

        init(_ manager: ModoraManager, lease: ScopeLease?, windowRoot: Bool) {
            self.manager = manager
            self.lease = lease
            generation = manager.contextGeneration
            self.windowRoot = windowRoot
        }
    }

    @MainActor
    private static var ownerKey: UInt8 = 0

    /// 仅处理直接交付的根引用。值类型不桥接成临时对象，也不遍历其成员。
    @MainActor
    package static func recordWindow<T>(_ value: T, manager: ModoraManager, register: Bool) throws {
        guard Swift.type(of: value as Any) is AnyClass else { return }
        let object = value as AnyObject
        if let previous = objc_getAssociatedObject(object, &ownerKey) as? Ownership {
            guard previous.manager === manager, previous.generation == manager.contextGeneration
            else {
                throw ModoraError.alreadyBound(Swift.type(of: object))
            }
            return
        }
        guard register else { return }
        objc_setAssociatedObject(
            object,
            &ownerKey,
            Ownership(manager, lease: nil, windowRoot: true),
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }

    /// 窗口根不能被重新包装为另一个作用域。手写协议对象在旧租约结束后可再次显式绑定。
    @MainActor
    package static func checkOwner(
        _ object: AnyObject,
        lease: ScopeLease?,
        manager: ModoraManager?
    ) throws {
        if let previous = objc_getAssociatedObject(object, &ownerKey) as? Ownership {
            if previous.windowRoot || (previous.lease?.ended == false && previous.lease !== lease) {
                throw ModoraError.alreadyBound(Swift.type(of: object))
            }
            if let lease, previous.lease === lease { return }
        }
        if let lease, let manager {
            objc_setAssociatedObject(
                object,
                &ownerKey,
                Ownership(manager, lease: lease, windowRoot: false),
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }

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
        ended = true
        coordinator = nil
        // 不能删除后来由其它窗口建立的关联。
        if let root, objc_getAssociatedObject(root, &Self.key) as? ScopeLease === self {
            objc_setAssociatedObject(root, &Self.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        root = nil
    }

    // 外部作用域在同步绑定完成后统一启用交付保护。普通模块销毁回调沿用自身生命周期。
    @MainActor
    private weak var window: ModoraManager?
    @MainActor
    private var generation: UUID?

    @MainActor
    package func protectDelivery(in manager: ModoraManager) {
        window = manager
        generation = manager.contextGeneration
    }

    /// 即使构造闭包提前泄露对象，异步准备期间也不能读到未提交实例。
    /// 重置意图先切换代次，实际清理命令稍后执行，中间这段时间同样禁止读取。
    @MainActor
    package var permitsRead: Bool {
        guard let generation else { return true }
        return coordinator != nil && window?.contextGeneration == generation
    }

    @MainActor
    package var isValid: Bool { coordinator != nil && permitsRead }

    deinit {
        coordinator?.submit(id)
    }
}
