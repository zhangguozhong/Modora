#if compiler(>=6.3) && !MODORA_TEST_OBJC && !MODORA_TEST_CLASSLIST
import Foundation
import MachO
import ObjectiveC

enum MachOSectionScanner {
    static func collect(into report: inout TypeDiscoveryResult) {
        var seen = Set<ObjectIdentifier>()
        for index in 0..<_dyld_image_count() {
            guard let header = _dyld_get_image_header(index),
                header.pointee.magic == MH_MAGIC_64
            else {
                continue
            }
            let image = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)
            var size: UInt = 0
            // 使用系统返回的映射地址，避免自行计算地址偏移。没有注册段的镜像直接略过。
            guard let base = getsectiondata(image, "__DATA", "__modora_v1", &size) else {
                continue
            }
            var textSize: UInt = 0
            // 检查记录长度、对齐及整数范围后才能安全地按固定步长读内存。
            guard let code = getsectiondata(image, "__TEXT", "__text", &textSize),
                MemoryLayout<ModoraRegistrationRecord>.stride == 16,
                size.isMultiple(of: 16), size <= UInt(Int.max),
                UInt(bitPattern: base).isMultiple(of: 8)
            else {
                report.issues.append("Invalid registry layout in image \(index)")
                continue
            }
            let startAddress = UInt(bitPattern: code)
            for offset in stride(from: 0, to: Int(size), by: 16) {
                let raw = UnsafeRawPointer(base).advanced(by: offset)
                let address = raw.load(fromByteOffset: 8, as: UInt.self)
                // 只有版本匹配且工厂指针落在本镜像代码区时才调用。先判断下界再相减，避免下溢。
                guard raw.load(as: UInt64.self) == 0x4D4F444F52410001,
                    address >= startAddress, address - startAddress < textSize
                else {
                    report.issues.append("Rejected registry entry \(index)+\(offset)")
                    continue
                }
                let factory = raw.load(fromByteOffset: 8, as: (@convention(c) () -> AnyClass).self)
                let type: AnyClass = factory()
                if seen.insert(ObjectIdentifier(type)).inserted {
                    report.types.append(type)
                }
            }
        }
    }
}
#endif
