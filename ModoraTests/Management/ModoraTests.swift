import XCTest
import ModoraCore
import ModoraModule
import ModoraRouter
import ModoraService

@SubApp
final class Independent: SubApplication {}
final class ModoraTests: XCTestCase {
    @MainActor
    func testDiscovery() async {
        XCTAssertTrue(
            ModoraManager().modules.contains {
                $0.type == Independent.self
            }
        )
    }
}

extension ModoraTests {
    @MainActor
    func testGeneratedNameAndLazyDiscovery() {
        let modora = ModoraManager()
        XCTAssertEqual(
            modora.modules.first {
                $0.type == Independent.self
            }?.name,
            "Independent"
        )
        XCTAssertTrue(modora.logs.isEmpty)
        XCTAssertTrue(modora.instances.isEmpty)
    }
}

@Registered
final class PlainRegistration {}
private final class NotRegistered: SubApplication {}

extension ModoraTests {
    @MainActor
    func testCompilerChoosesBackendAndBothMacros() {
        #if compiler(>=6.3) && !MODORA_TEST_OBJC && !MODORA_TEST_CLASSLIST
        XCTAssertEqual(ModoraTypeRegistry.backend, .machO)
        #elseif MODORA_TEST_OBJC
        XCTAssertEqual(ModoraTypeRegistry.backend, .objectiveC)
        #else
        XCTAssertEqual(ModoraTypeRegistry.backend, .machOClassList)
        #endif
        let report = ModoraTypeRegistry.scan()
        XCTAssertTrue(report.issues.isEmpty, "\(report.issues)")
        XCTAssertEqual(
            report.types.filter {
                $0 == PlainRegistration.self
            }.count,
            1
        )
        XCTAssertEqual(
            report.types.filter {
                $0 == Independent.self
            }.count,
            1
        )
        XCTAssertFalse(
            report.types.contains {
                $0 == NotRegistered.self
            }
        )
        XCTAssertFalse(
            ModoraManager().modules.contains {
                $0.type == PlainRegistration.self
            }
        )
    }
}

// 使用与宏生成项相似的名称，验证发现逻辑按父类身份过滤而非按字符串匹配。
private final class __modoraEntry_Decoy: NSObject {}

@Registered
private final class PrivateRegistration: NSObject {}

extension ModoraTests {
    func testRepeatedScansIgnoreUnrelatedClassNames() {
        for _ in 0..<3 {
            let report = ModoraTypeRegistry.scan()
            XCTAssertTrue(report.issues.isEmpty)
            XCTAssertEqual(
                report.types.filter {
                    $0 == PrivateRegistration.self
                }.count,
                1
            )
            XCTAssertFalse(
                report.types.contains {
                    $0 == __modoraEntry_Decoy.self
                }
            )
            XCTAssertEqual(Set(report.types.map(ObjectIdentifier.init)).count, report.types.count)
        }
    }
}
