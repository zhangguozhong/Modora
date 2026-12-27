import Foundation

/// safe 要求没有使用者，cascade 同时禁用依赖它的模块。
/// releaseUnused 也要求没有使用者，随后回收不再共享的上游实例。
public enum ModuleUnloadPolicy {
    case safe
    case cascade
    case releaseUnused
}
