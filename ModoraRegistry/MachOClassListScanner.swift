#if !MODORA_TEST_OBJC && (compiler(<6.3) || MODORA_TEST_CLASSLIST)
import Foundation
import MachO
import ObjectiveC

enum MachOClassListScanner {
    static func collect(into report: inout TypeDiscoveryResult) {
        var seen = Set<ObjectIdentifier>()
        // 旧工具链读取链接器生成的类表。共享缓存中的系统库不包含业务注册类。
        let strideBytes = MemoryLayout<AnyClass?>.stride
        let root = ObjectIdentifier(ModoraRegistrationAnchor.self)
        for index in 0..<_dyld_image_count() {
            guard let header = _dyld_get_image_header(index),
                header.pointee.magic == MH_MAGIC_64,
                header.pointee.flags & MH_DYLIB_IN_CACHE == 0
            else {
                continue
            }
            let image = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)
            // 不同链接器可能把类表放到不同数据段。这些是 Mach-O 段名，无需配置业务镜像路径。
            for segment in ["__DATA_CONST", "__DATA", "__AUTH_CONST", "__DATA_DIRTY"] {
                var size: UInt = 0
                guard let base = getsectiondata(image, segment, "__objc_classlist", &size) else {
                    continue
                }
                guard size <= UInt(Int.max), Int(size).isMultiple(of: strideBytes),
                    Int(bitPattern: base).isMultiple(of: MemoryLayout<AnyClass?>.alignment)
                else {
                    report.issues.append("Invalid class list in image \(index)")
                    continue
                }
                let raw = UnsafeRawPointer(base)
                for offset in stride(from: 0, to: Int(size), by: strideBytes) {
                    // 先用运行时检查直接父类，再做 Swift 类型转换，避免向无关系统类发消息。
                    guard let candidate = raw.load(fromByteOffset: offset, as: AnyClass?.self),
                        let parent = class_getSuperclass(candidate),
                        ObjectIdentifier(parent) == root,
                        let anchor = candidate as? ModoraRegistrationAnchor.Type,
                        let type = anchor.registeredType
                    else {
                        continue
                    }
                    if seen.insert(ObjectIdentifier(type)).inserted {
                        report.types.append(type)
                    }
                }
            }
        }
    }
}
#endif
