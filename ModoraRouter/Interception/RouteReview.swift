import Foundation
import ModoraCore

/// 一次原始请求的审核状态，跨重定向与恢复沿用同一取消观察者、序号和总期限。
@MainActor
final class RouteReview {
    let request: ScheduledRequest
    let generation: UUID
    let send: @MainActor (OperationCommand) -> Void
    var command: OperationCommand
    var task: Task<Void, Never>?
    var ticket: RouteSuspension?
    var sharedKey: RequirementCoordinator.Key?
    var completedRequirements: Set<RouteRequirement> = []
    /// 仅保存本轮异步检查期间成功的同源条件。检查重新开始时清空，无需全局版本表。
    var changedDuringCheck: Set<RouteRequirement> = []
    /// 历史集合只用于检测条件循环。本轮恢复源决定是否要套用共享恢复策略。
    var recoveringShared = false
    var invalidatedCheck = false
    var waitingActivation = false
    var deferred = false
    var ordered = false
    var waitingTurn = false
    var approved = false
    var visited = Set<ObjectIdentifier>()
    var affected = Set<ObjectIdentifier>()
    var source: ModuleRouter?
    var backing = false
    var backID: ObjectIdentifier?
    var token: UUID?
    var redirects = 0
    var resumptions = 0
    init(
        _ request: ScheduledRequest,
        _ generation: UUID,
        _ command: OperationCommand,
        _ send: @escaping @MainActor (OperationCommand) -> Void
    ) {
        self.request = request
        self.generation = generation
        self.command = command
        self.send = send
    }
}
