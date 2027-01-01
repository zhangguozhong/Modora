import Foundation
import ModoraDeepLink
import ModoraTesting
import ModoraService
import XCTest

/// 显式选择一个出站模板，只有声明为参数的字段才会进入 URL。
@DeepLink("/export/:identifier", "/export")
private struct ExportRequest: DeepLinkExportable, Equatable {
    static var canonicalPath: String { "/export/:identifier" }
    let identifier: String
    let note: String?
    var linkParameters: [String: String] {
        var fields = ["identifier": identifier]
        fields["note"] = note
        return fields
    }
}

private final class Identity {}
@MainActor
final class ExportAndIsolationTests: XCTestCase {
    func testExplicitExportAndRoundTrip() throws {
        let origin = "sample://app"
        let resolver = try DeepLinkResolver(origins: [origin])
        for note in ["A&B = 你好+?%/#", nil, ""] {
            let request = ExportRequest(identifier: "ID+%23", note: note)
            let url = try resolver.url(for: request)
            XCTAssertEqual(try resolver.route(for: url) as? ExportRequest, request)
            XCTAssertTrue(url.absoluteString.hasPrefix(origin + "/export/ID%2B%2523"))
            XCTAssertEqual(url.query == nil, note == nil)
        }
        for invalid in ["/", "..", ".", "", "\\", "\n"] {
            XCTAssertThrowsError(
                try resolver.url(for: ExportRequest(identifier: invalid, note: nil))
            )
        }
        let r = ExportRequest(identifier: "1", note: nil)
        XCTAssertThrowsError(try resolver.url(for: r, origin: "sample://untrusted"))
        let multiple = try DeepLinkResolver(origins: [origin, "https://example.org"])
        XCTAssertThrowsError(try multiple.url(for: r))
        XCTAssertEqual(
            try multiple.url(for: r, origin: origin).absoluteString,
            origin + "/export/1"
        )
        let empty = try DeepLinkResolver(origins: [origin], mappings: [])
        XCTAssertThrowsError(try empty.url(for: r))
    }

    func testSharedApplicationContextIsExplicit() async throws {
        let context = ApplicationContext()
        let shared = ServiceFactory(Identity.self, scope: .application) { Identity() }
        func window(_ context: ApplicationContext?) -> ModoraManager {
            .testing(types: []) {
                $0.applicationContext = context
                $0.override(shared)
            }
        }
        let a = window(context), b = window(context), c = window(nil)
        let x = try await a.service(Identity.self), y = try await b.service(Identity.self)
        let z = try await c.service(Identity.self)
        XCTAssertTrue(x === y)
        XCTAssertFalse(z === x)
        a.resetSession()
        await a.waitUntilIdle()
        let after = try await b.service(Identity.self)
        XCTAssertTrue(after === y)
    }
}
