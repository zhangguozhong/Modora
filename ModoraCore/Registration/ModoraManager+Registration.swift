import Foundation

extension ModoraManager {
    // 根据当前启用的入口重建服务与路由索引，同步更新冲突诊断。
    func rebuildModuleCatalog() {
        moduleCatalog = ModuleCatalog(
            modules.filter {
                !disabledModuleIDs.contains($0.id)
            },
            byID: modulesByID,
            disabled: disabledModuleIDs
        )
        configurationIssues = registryIssues + moduleCatalog.issues
        lastError = configurationIssues.first
    }

    /// 启用和卸载共享目录重建入口，索引和诊断必须来自同一次遍历。
    func enableModule(_ item: ModuleDescriptor) {
        guard disabledModuleIDs.remove(item.id) != nil else {
            return
        }
        moduleStates[item.id] = .registered
        rebuildModuleCatalog()
        appendLog(for: item, message: "已启用")
    }
}
