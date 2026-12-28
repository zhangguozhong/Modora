import Foundation
import ModoraCore
import ModoraPresentation

/// 宏发现和手动 types 两条路径都经这里安装。即使宿主仅调用 didFinishLaunching，
/// 协议默认实现对本方法的引用也会保留模块及展示的协议见证表。
@MainActor
final class ModuleEngine: ModuleWindow {
    var validationFailure: (@MainActor (ModuleDescriptor, EntryValidationFailure) -> Void)?
    var durations: [ModuleDescriptor.ID: TimeInterval] = [:]
    var metrics: [ModuleDescriptor.ID: ModuleStartupMetrics] = [:]
    var timer: IdleReclamationTimer?
    func discardMetrics(_ id: ModuleDescriptor.ID) {
        durations[id] = nil
        metrics[id] = nil
    }

    nonisolated static func descriptor(
        _ type: any ApplicationModule.Type,
        app: (any ApplicationEntry.Type)? = nil
    ) -> ModuleDescriptor {
        descriptor(
            type,
            app: app,
            event: type as? any SystemEventHandling.Type,
            launch: type as? any ApplicationLaunchRegistration.Type
        )
    }
    nonisolated static func descriptor(
        _ type: any ApplicationModule.Type,
        app: (any ApplicationEntry.Type)? = nil,
        event: (any SystemEventHandling.Type)?,
        launch: (any ApplicationLaunchRegistration.Type)?
    ) -> ModuleDescriptor {
        return ModuleDescriptor(type: type, app: app, event: event, launch: launch) { store in
            guard store.module == nil else {
                return
            }
            store.module = {
                $0
            }
            store.presentation = {
                $0
            }
        }
    }
}

extension ModoraManager {
    /// 注册记录由发现线程产生，任务只能在宿主的主执行器启动回调内调用。
    package func registerLaunchTask(_ type: Any.Type) {
        (type as? any ApplicationLaunchRegistration.Type)?.registerAtLaunch()
    }

    /// 首次创建实例或查询指标时才分配窗口状态，不保存管理器的反向引用。
    var moduleEngine: ModuleEngine {
        if let engine = capabilities.moduleWindow as? ModuleEngine {
            return engine
        }
        let engine = ModuleEngine()
        capabilities.moduleWindow = engine
        return engine
    }
}
