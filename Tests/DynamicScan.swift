import ModoraRegistry
import Darwin

@Registered
private final class LocalFeature {}

@main
struct DynamicScan {
    static func main() {
        let initial = ModoraTypeRegistry.snapshot
        precondition(
            initial.issues.isEmpty && initial.types.count == 1
                && initial.types[0] == LocalFeature.self
        )
        guard dlopen(CommandLine.arguments[1], RTLD_NOW | RTLD_LOCAL) != nil else {
            fatalError(String(cString: dlerror()))
        }
        // Keep the image loaded for the lifetime of its Swift type metadata.
        for _ in 0..<3 {
            let next = ModoraTypeRegistry.scan()
            precondition(next.issues.isEmpty && next.types.count == 2)
            precondition(Set(next.types.map(ObjectIdentifier.init)).count == 2)
            precondition(
                next.types.contains {
                    $0 == LocalFeature.self
                }
            )
        }
        precondition(ModoraTypeRegistry.snapshot.types.count == 1)
        print("PASS: dynamic image, cached snapshot and explicit rescan")
    }
}
