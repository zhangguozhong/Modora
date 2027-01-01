import Contracts
import ModoraService

/// 保留模块限定名，构建工具才能在多个 Target 存在同名接口时精确比对。
@Service(Contracts.Login.self)
final class Backend: Contracts.Login {
    let name = "Modora"
}

/// 同名的 Caller.Cache 属于另一模块，两者不应互相覆盖。
@Service
final class Cache {}
