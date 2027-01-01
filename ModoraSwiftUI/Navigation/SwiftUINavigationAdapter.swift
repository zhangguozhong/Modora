import Combine
import SwiftUI
import ModoraPresentation
import ModoraRouter

/// 使用项目原有的类型化路径。读取和写入都必须指向同一个窗口的存储，避免缓存旧 Binding。
/// 一个会话只管理一个连续区段。宿主应在根视图持有适配器，读写闭包避免强引用适配器自身。
@MainActor
public final class SwiftUINavigationAdapter<Item: Hashable>: ObservableObject {
    @Published
    private var version = 0
    private var writing = false
    // 同一展示回执内复用 Binding 的位置身份。管理器的忙闲通知也可能刷新宿主，
    // 每次重新构造 Binding 会让系统在同一帧重复登记导航请求，丢失首次推进。
    private var currentBinding: Binding<[Item]>?
    /// 保留最后一次有效的宿主后缀，拒绝越界写入时也要恢复上层非受管页面。
    private var suffix: [Item] = []
    private var expected: [UUID] = []
    private let read: () -> [Item]
    private let write: ([Item]) -> Void
    public var path: [Item] { read() }
    private var staged: [Item]?
    /// 同一批命令可能先推入临时页面再立即返回。存储仍逐次确认，
    /// 系统导航只消费本批最终路径，避免在交互动画中途再触发反向转场。
    private var displayed: [Item]?
    private func publishPath(_ value: [Item]) {
        displayed = value
        invalidateBinding()
        version &+= 1
    }
    private var applying = false
    private var invalid = false
    private var revision: UInt64 = 0
    /// 两个受管访问之间可能夹有原生项。完整保存中间段，恢复时不按令牌重建原生页面。
    private var middle: [Item] = []
    private var committed: [Item] { boundary + middle + suffix }
    private func remember(_ items: [Item]) {
        guard let end = items.lastIndex(where: { extract($0) != nil }) else {
            boundary = items
            middle = []
            suffix = []
            return
        }
        middle = Array(items[boundary.count...end])
        suffix = Array(items.dropFirst(end + 1))
    }
    private func invalidateBinding() {
        revision &+= 1
        currentBinding = nil
    }
    /// 宿主 setter 可以吞写、改写或同步重入。写入后再核对原绑定和完整数组。
    private func store(_ items: [Item]) -> Bool {
        guard !writing, !invalid else { return false }
        let stamp = key
        let serial = revision
        writing = true
        if read() != items { write(items) }
        let actual = read()
        writing = false
        if key == nil, stamp != nil, !invalid, actual == items {
            // setter 同步关闭连接，待原 setter 返回后才清理自身写入的访问。
            _ = store(actual.filter { extract($0) == nil })
            return false
        }
        guard key == stamp, revision == serial, !invalid, actual == items else { return false }
        invalidateBinding()
        return true
    }
    // 改写只增加宿主覆盖时暂停授权，禁止把覆盖当作离栈。
    private func refused(_ prior: [Item]) {
        let actual = read()
        if actual == prior { return }
        let base = boundary + middle
        guard actual.starts(with: base), actual.compactMap(extract) == expected else {
            loseAuthority()
            return
        }
        displayed = actual
        suffix = Array(actual.dropFirst(base.count))
        invalidateBinding()
        version &+= 1
    }
    private func loseAuthority() {
        invalid = true
        invalidateBinding()
        if let key { session.close(key) }
    }
    private func render(_ next: NavigationProjection?) {
        if next != nil && next == applied && (writing || staged != nil) { return }
        invalidateBinding()
        guard let next else {
            let old = key
            displayed = nil
            key = nil
            applied = nil
            staged = nil
            if old != nil && !writing && !invalid {
                let foreign = read().filter { extract($0) == nil }
                _ = store(foreign)
            }
            return
        }
        guard next.binding == key, !invalid, !writing else { return }
        let actual = read()
        let items: [Item]
        if actual.compactMap(extract) == next.ids && actual.starts(with: boundary) {
            items = actual
        } else if expected.contains(where: { !next.ids.contains($0) })
            && next.ids.allSatisfy(expected.contains)
        {
            items = committed.filter { item in extract(item).map(next.ids.contains) ?? true }
        } else {
            items = boundary + next.ids.map(embed) + suffix
        }
        guard store(items), session.frame == next else {
            loseAuthority()
            return
        }
        applied = next
        expected = next.ids
        remember(items)
        if displayed != nil,
            session.whenSettled(
                next.binding,
                notify: { [weak self] in
                    guard let self, self.applied == next, self.key == next.binding, !self.invalid
                    else { return }
                    self.publishPath(self.committed)
                }
            )
        {
            return
        }
        publishPath(items)
    }
    /// 预写只代表候选。失败仅恢复自身写入且尚未被外部覆盖的值。
    private func prepare() throws -> @MainActor (Bool) -> Void {
        guard let key, let ids = session.proposedIDs, staged == nil, !invalid, !writing,
            (applied == session.frame || (session.frame == nil && expected == ids)),
            let old = applied, read() == committed
        else { throw CancellationError() }
        // 挂起期间即使路径已恢复到没有原生后缀的形态，旧来源也不能借用新权限。
        let origin = session.manager?.scheduler.running?.nativeOrigin
        guard origin?() != false else { throw CancellationError() }
        let base = session.frame
        let prior = committed
        let next: [Item]
        if ids == expected {
            next = prior
        } else if ids.count == expected.count + 1 && ids.starts(with: expected),
            let token = ids.last
        {
            guard suffix.isEmpty || origin != nil
            else { throw CancellationError() }
            next = prior + [embed(token)]
        } else if expected.starts(with: ids), let last = ids.last,
            let end = prior.lastIndex(where: { extract($0) == last })
        {
            guard suffix.isEmpty else { throw CancellationError() }
            next =
                session.manager?.scheduler.running?.explicitTarget == true
                ? Array(prior[...end]) : Array(prior.dropLast())
            guard next.compactMap(extract) == ids else { throw CancellationError() }
        } else {
            guard suffix.isEmpty, middle.count == expected.count else { throw CancellationError() }
            next = boundary + ids.map(embed)
        }
        staged = next
        guard store(next), self.key == key, applied == old, session.frame == base else {
            staged = nil
            if self.key == key { refused(prior) }
            throw CancellationError()
        }
        return { [weak self] ok in
            guard let self, self.key == key else { return }
            self.staged = nil
            if ok { return }
            if self.read() == prior { return }
            guard self.read() == next, self.store(prior) else {
                self.loseAuthority()
                return
            }
        }
    }
    public let session: NavigationSession
    private var applied: NavigationProjection?
    /// 受控期间由宿主隐藏系统返回并通过管理器请求返回。
    public var controlled: Bool {
        // setter 可能同步重入宿主。此时新页面尚未发布，也必须按候选的返回约束渲染。
        applied?.controlled == true || session.preparingControlledReturn
    }
    private let embed: (UUID) -> Item
    private let extract: (Item) -> UUID?
    private var key: UUID?
    private var boundary: [Item]
    /// embed 和 extract 必须是互逆的纯映射，外部页面的 extract 返回 nil。
    public init(
        _ session: NavigationSession? = nil,
        read: @escaping () -> [Item],
        write: @escaping ([Item]) -> Void,
        embed: @escaping (UUID) -> Item,
        extract: @escaping (Item) -> UUID?
    ) {
        self.session = session ?? NavigationSession()
        self.embed = embed
        self.extract = extract
        self.read = read
        self.write = write
        boundary = []
    }
    /// 根视图绑定一次。旧 Binding 的写入不会越过本次绑定的版本边界。
    @discardableResult
    public func attach(_ manager: ModoraManager) -> Bool {
        guard !writing, !applying, staged == nil else { return false }
        let prefix = Array(read().prefix { extract($0) == nil })
        guard let token = session.bind(manager, render: { [weak self] next in self?.render(next) })
        else { return false }
        key = token
        invalid = false
        boundary = prefix
        suffix = Array(read().filter { extract($0) == nil }.dropFirst(prefix.count))
        session.prepareHost = { [weak self] _ in
            guard let self else { throw CancellationError() }
            return try self.prepare()
        }
        session.validateHost = { [weak self] in
            guard let self, self.key == token, !self.invalid, !self.writing,
                let staged = self.staged
            else { return false }
            return self.read() == staged
        }
        middle = []
        session.captureNative = { [weak self] in
            guard let self, !self.invalid, !self.suffix.isEmpty, !self.expected.isEmpty else {
                return nil
            }
            let version = self.revision
            return { [weak self] in
                guard let self else { return false }
                return !self.invalid && self.revision == version && self.read() == self.committed
                    && self.staged == nil
            }
        }
        session.hostProof = { [weak self, weak manager] in
            guard let self, let manager, self.key == token, !self.invalid, !self.writing,
                self.staged == nil, self.suffix.isEmpty, let frame = self.applied,
                frame == self.session.frame, frame.snapshot.receipt == manager.navigationReceipt,
                frame.ids.last == manager.presentationID
            else { return false }
            return self.read() == self.committed
        }
        session.sync()
        return !invalid && key == token
    }
    public var binding: Binding<[Item]> {
        if let currentBinding { return currentBinding }
        let old = applied, serial = revision, before = read()
        // 预写期间底层存储已有候选，NavigationStack 只读取已验证的投影。
        // 避免 UIKit/SwiftUI 在同一轮事务重入时提前挂载或拆除页面。
        let result = Binding<[Item]>(
            get: { [weak self] in
                guard let self else { return [] }
                return self.displayed ?? self.committed
            },
            set: { [weak self] next in
                guard let self, !self.invalid, !self.writing, !self.applying, self.staged == nil,
                    let old, old.binding == self.key, old == self.applied,
                    serial == self.revision, self.committed == before, self.read() == before,
                    before != next
                else { return }
                self.applying = true
                defer { self.applying = false }
                // 上一次物理返回已消费展示回执，目标仍在审核。此时仅允许当前绑定继续退到
                // 原始宿主前缀，不能借空回执去往其他目标，也不能接受旧 Binding 的重放。
                guard old == self.session.frame else {
                    if self.canExitDuringReview(next, old), self.store(next) {
                        self.accept(next, old)
                    }
                    return
                }
                let ids = next.compactMap(self.extract)
                guard !old.controlled || ids == old.ids else {
                    // 原生 dismiss 可能先移除目的页，再向 Binding 交付缩短后的路径。
                    // 若审核策略恰好在转场中收紧，原值不变不足以触发系统复原。
                    // 仅在命中同一次访问、真实回退到受管前驱时重新投影已获准的栈顶。
                    if !ids.isEmpty, old.ids.starts(with: ids), before.starts(with: next),
                        let top = old.ids.last
                    {
                        let restored = self.boundary + [self.embed(top)] + self.suffix
                        if self.displayed != restored { self.publishPath(restored) }
                    }
                    return
                }
                if !old.ids.isEmpty {
                    if ids == old.ids {
                        guard next.starts(with: self.boundary + self.middle) else { return }
                    } else {
                        guard before.starts(with: next), old.ids.starts(with: ids),
                            ids.count < old.ids.count
                        else { return }
                    }
                } else if !ids.isEmpty {
                    return
                }
                guard self.store(next), self.session.frame == old else {
                    if self.key == old.binding { self.refused(before) }
                    return
                }
                self.accept(next, old)
            }
        )
        currentBinding = result
        return result
    }
    /// 原生绑定和宿主直接写入共用同一个退出条件。审核期间没有可用回执，
    /// 只认可原绑定退回完整宿主前缀，不能据此转入任意其他页面。
    private func canExitDuringReview(_ items: [Item], _ old: NavigationProjection) -> Bool {
        session.frame == nil && old.binding == key && old == applied && !old.controlled
            && !expected.isEmpty && items == boundary
    }
    private func accept(_ items: [Item], _ old: NavigationProjection) {
        guard old.binding == key, items == read(),
            old == session.frame || canExitDuringReview(items, old)
        else { return }
        let ids = items.compactMap(extract)
        let was = expected
        invalidateBinding()
        if old.controlled && ids != old.ids {
            if !store(committed) { loseAuthority() }
            return
        }
        displayed = items
        if ids.isEmpty {
            expected = []
            boundary = items
            middle = []
            suffix = []
            if !was.isEmpty { session.departed(old.binding) }
        } else {
            guard was.starts(with: ids), items.starts(with: boundary),
                (was == ids ? items.starts(with: boundary + middle) : committed.starts(with: items))
            else {
                loseAuthority()
                return
            }
            remember(items)
            if !suffix.isEmpty { session.manager?.suspendPageTasks() }
            expected = ids
            if ids != was { session.returned(old, remaining: ids) }
        }
        version &+= 1
    }
    /// 仅供宿主绕过 binding 改动原始数组时从统一的变更入口调用。
    public func observedChange() {
        guard !invalid, !writing, !applying, staged == nil, let old = applied else { return }
        let value = read()
        if value != committed { accept(value, old) }
    }
    public func pause() { if let key { session.pause(key) } }
    public func close() { if let key { session.close(key) } }
}
