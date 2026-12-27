import Foundation

extension ModoraManager {
    // 根据当前启用的入口重建服务与路由索引，同步更新冲突诊断。
    func rebuildRegistrationCatalog() {
        catalog = RegistrationCatalog(
            modules.filter {
                !disabledModuleIDs.contains($0.id)
            },
            capabilities: capabilities,
            byID: modulesByID,
            independent: independentServices,
            disabled: disabledModuleIDs
        )
        configurationIssues = registryIssues + catalog.issues
        lastError = configurationIssues.first
    }

    /// 启用和卸载共享目录重建入口，索引和诊断必须来自同一次遍历。
    func enableModule(_ item: ModuleDescriptor) {
        guard disabledModuleIDs.remove(item.id) != nil else {
            return
        }
        moduleStates[item.id] = .registered
        rebuildRegistrationCatalog()
        appendLog(for: item, message: "已启用")
    }
}
