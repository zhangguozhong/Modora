#if MODORA_TEST_OBJC
import Foundation
import MachO
import ObjectiveC

enum ClassEnumerationBaseline {
    static func collect(into report: inout TypeDiscoveryResult) {
        var seen = Set<ObjectIdentifier>()
        // 仅用于对照实验。原始指针由系统分配，遍历结束后释放。
        var count: UInt32 = 0
        if let classes = objc_copyClassList(&count) {
            defer {
                free(UnsafeMutableRawPointer(classes))
            }
            for index in 0..<Int(count) {
                let candidate: AnyClass = UnsafeRawPointer(classes).load(
                    fromByteOffset: index * MemoryLayout<AnyClass>.stride,
                    as: AnyClass.self
                )
                guard let parent = class_getSuperclass(candidate),
                    ObjectIdentifier(parent) == ObjectIdentifier(ModoraRegistrationAnchor.self),
                    let anchor = candidate as? ModoraRegistrationAnchor.Type,
                    let type = anchor.registeredType
                else {
                    continue
                }
                if seen.insert(ObjectIdentifier(type)).inserted {
                    report.types.append(type)
                }
            }
        } else {
            report.issues.append("Unable to enumerate Objective-C registrations")
        }
    }
}
#endif
