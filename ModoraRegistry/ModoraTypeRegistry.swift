import Foundation

/// 读取进程已加载的可信镜像。调用方应避免扫描期间并发装卸动态库。
/// 这里只校验记录格式和地址范围，不能用来验证不可信代码。
public enum ModoraTypeRegistry {
    /// 专用段和系统类表是正式路径。全进程枚举只用于性能对照。
    public enum Backend: String, Sendable {
        case machO
        case objectiveC
        case machOClassList
    }
    #if compiler(>=6.3) && !MODORA_TEST_OBJC && !MODORA_TEST_CLASSLIST
    public static let backend = Backend.machO
    #elseif MODORA_TEST_OBJC
    public static let backend = Backend.objectiveC
    #else
    public static let backend = Backend.machOClassList
    #endif

    /// 进程内首次访问时计算一次。后续动态加载的镜像不会改变已有快照。
    public static let snapshot = scan()
    public static func types() -> [Any.Type] {
        snapshot.types
    }

    /// 重新读取当前镜像。结果独立于默认快照，可传给新容器使用。
    public static func scan() -> TypeDiscoveryResult {
        let start = ProcessInfo.processInfo.systemUptime
        var report = TypeDiscoveryResult()
        #if compiler(>=6.3) && !MODORA_TEST_OBJC && !MODORA_TEST_CLASSLIST
        MachOSectionScanner.collect(into: &report)
        #elseif MODORA_TEST_OBJC
        ClassEnumerationBaseline.collect(into: &report)
        #else
        MachOClassListScanner.collect(into: &report)
        #endif
        report.elapsed = ProcessInfo.processInfo.systemUptime - start
        return report
    }
}
