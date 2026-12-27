#if compiler(>=6.3) && !MODORA_TEST_OBJC && !MODORA_TEST_CLASSLIST
import ModoraRegistry

// Exercise malformed records without dereferencing invalid addresses.
@used
@section("__DATA,__modora_v1")
private let badAddress: (UInt64, UInt64) = (0x4D4F444F52410001, 0)
@used
@section("__DATA,__modora_v1")
private let badVersion: (UInt64, UInt64) = (0, 0)

@main
struct BadRecord {
    static func main() {
        let report = ModoraTypeRegistry.scan()
        precondition(report.types.isEmpty && report.issues.count == 2)
        print("PASS: rejected incompatible records")
    }
}
#else
import ModoraRegistry
@main
struct EmptyRegistry {
    static func main() {
        let report = ModoraTypeRegistry.scan()
        precondition(report.types.isEmpty && report.issues.isEmpty)
        print("PASS: empty Objective-C registry")
    }
}
#endif
