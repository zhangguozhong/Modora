import Foundation

/// 只提供测试所需的值快照，不向观察者暴露模块实例、错误对象或事务控制权。
@MainActor
package protocol TestSink: AnyObject {
    func record(_ event: ModuleLifecycleEvent, _ name: String)
    func record(_ state: LifecycleSnapshot)
    func record(_ phase: DiagnosticEvent.Phase)
    func delivery() -> @MainActor (RequestEvent) -> Void
}
