/// 系统状态变化只同步通知已加载实例，不触发模块预热，也无需异步汇总返回值。
@MainActor
public protocol MemoryPressureHandling: AnyObject {
    func didReceiveMemoryWarning()
}

@MainActor
public protocol ProtectedDataHandling: AnyObject {
    func protectedDataAvailabilityChanged(_ available: Bool)
}

@MainActor
public protocol SignificantTimeChangeHandling: AnyObject {
    func significantTimeDidChange()
}
