import Foundation

/// 每次事务最多交付一次。错误仅在回调中交给宿主，框架不会把业务参数或错误对象放进快照。
public struct DiagnosticEvent {
    public enum Category: String, Sendable {
        case module, router, service, event
    }
    /// 诊断字段采用稳定枚举，业务不必解析日志或比较显示字符串。
    public enum Operation: String, Sendable {
        case start, prewarm, prepare, open, resolve, perform, service, bind, lazy
    }
    public enum Phase: String, Sendable {
        case preparing, validating, committing, committed, rollingBack, rolledBack
        var canFinish: Bool {
            self == .preparing || self == .validating
        }
    }
    public enum Reason: String, Sendable {
        case timeout, capacity, sourceRevoked, cancelled, unloaded
    }
    public let operationID: UUID
    public let category: Category
    public let operation: Operation
    public let phase: DiagnosticEvent.Phase
    public let module: String?
    public let route: String?
    public let duration: TimeInterval
    public let error: (any Error)?
    public let cancellationReason: Reason?
    /// 宿主直接撤销受保护区段时置为 true。沿用已有的来源失效分类，
    /// 保持调用方对 Operation 与 Reason 的穷举 switch 可以按原样编译。
    public internal(set) var isExternalNavigationExit = false
}

/// 主执行器上按需生成的值快照。类型名只供展示，绝不参与注册、查找或依赖判断。
public struct DiagnosticSnapshot: Sendable {
    public let activeModules: [String]
    public let dependencies: [String: [String]]
    public let cachedServiceCount: Int
    public let scopeCount: Int
    /// 快照不包含调用参数、业务对象、回调或 Task 句柄。
    public let presentationID: UUID?
    public let retainedPageCount: Int
    public let subscriptionCount: Int
    public let pendingResultCount: Int
    public let pageTaskCount: Int
    /// 窗口生命周期内累计发出取消信号的受管页面任务数。
    public let cancelledPageTaskCount: Int
    /// 失效的激活凭据在管理器输入校验处被拒绝的次数。
    public let rejectedPageInputCount: Int
    public let isRecoveringNavigation: Bool
    public let awaitingNavigationReview: Bool
    public let pendingCommands: Int
    public let operationID: UUID?
    public let phase: DiagnosticEvent.Phase?
    /// 每个模块已取消而未返回的任务，以及各任务已等待的秒数。
    public let drainingTasks: [String: [TimeInterval]]
}

extension ModoraManager {
    /// 不访问业务工厂，不触发惰性服务解析，返回值不持有窗口、模块或页面。
    public func diagnosticSnapshot() -> DiagnosticSnapshot {
        func name(_ id: ObjectIdentifier) -> String {
            guard let item = modulesByID[id] else {
                return String(describing: id)
            }
            return String(reflecting: item.routeSource ?? item.type)
        }
        var edges: [String: [String]] = [:]
        for (owner, providers) in dependencies.graph.providers {
            edges[name(owner), default: []].append(contentsOf: providers.map(name).sorted())
        }
        var tasks: [String: [TimeInterval]] = [:]
        for (id, ages) in eventState?.outstandingTasks ?? [:] {
            tasks[name(id), default: []].append(contentsOf: ages.sorted())
        }
        let suspended = retainedEntries
        let channels = (suspended.map(\.reply) + [pageCompletion]).compactMap { $0 }.filter {
            $0.isOpen
        }
        let subscriptions = channels.filter(\.isSubscription).count
        return DiagnosticSnapshot(
            activeModules: instances.keys.map(name).sorted(),
            dependencies: edges,
            cachedServiceCount: serviceCache?.cachedCount ?? 0,
            scopeCount: resourceScopes.count + (pageScope == nil ? 0 : 1)
                + suspended.compactMap(\.scope).count,
            presentationID: presentation?.token,
            retainedPageCount: suspended.count,
            subscriptionCount: subscriptions,
            pendingResultCount: channels.count - subscriptions,
            pageTaskCount: pageTasks.count,
            cancelledPageTaskCount: cancelledPageTaskCount,
            rejectedPageInputCount: rejectedPageInputCount,
            isRecoveringNavigation: fallbackRequest?.done == false,
            awaitingNavigationReview: pendingNative != nil,
            pendingCommands: scheduler.count + (pendingNavigation == nil ? 0 : 1),
            operationID: currentOperation?.operationID,
            phase: currentOperation?.phase,
            drainingTasks: tasks
        )
    }

    /// 仅供明确需要独立提交的宿主命令。调用时必须仍有写入权限，不能借此恢复失效的旧会话。
    /// 仅解除来源事务，既不切换线程，也不解除系统事件和目标窗口的约束。
    public func submitIndependently(_ submit: @MainActor () -> Void) {
        guard acceptsInput else {
            return
        }
        OperationOrigin.$current.withValue(nil) {
            submit()
        }
    }
}

extension ModoraManager {
    package func reportExternalExit() {
        guard !deliveringDiagnostic else { return }
        testSink?.record(.committed)
        guard let handler = onDiagnosticEvent else { return }
        deliveringDiagnostic = true
        defer { deliveringDiagnostic = false }
        handler(
            DiagnosticEvent(
                operationID: UUID(),
                category: .router,
                operation: .open,
                phase: .committed,
                module: nil,
                route: nil,
                duration: 0,
                error: nil,
                cancellationReason: .sourceRevoked,
                isExternalNavigationExit: true
            )
        )
    }
}
