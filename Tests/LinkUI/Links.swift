import XCTest

final class UIKitLinks: XCTestCase {
    /// 冷启动走 connectionOptions，已启动时走 openURLContexts，均需真实展示目标控制器。
    @MainActor
    func testColdAndWarm() throws {
        let app = XCUIApplication()
        app.terminate()
        for (path, title) in [
            ("message?title=First%20page", "First page"), ("message/Second", "Second")
        ] {
            app.open(try XCTUnwrap(URL(string: "modora-uitest://links/" + path)))
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 8))
        }
    }
}
