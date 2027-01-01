import XCTest

final class Navigation: XCTestCase {
    @MainActor
    func testRoundTrip() {
        let app = XCUIApplication()
        app.launch()
        let wallet = app.cells.containing(.staticText, identifier: "Wallet").firstMatch
        XCTAssertTrue(wallet.waitForExistence(timeout: 8))
        wallet.buttons["打开"].tap()
        app.buttons["收听会员电台"].tap()
        XCTAssertTrue(app.staticTexts["午夜爵士"].waitForExistence(timeout: 3))
        app.buttons["写一条收听笔记"].tap()
        XCTAssertTrue(app.staticTexts["收听笔记 · 午夜爵士"].waitForExistence(timeout: 3))
        // 通过当前页面的回调将结果送回电台，重建页面后仍可看见保存记录。
        app.buttons["保存并返回"].tap()
        XCTAssertTrue(app.staticTexts["最近保存 · 午夜爵士"].waitForExistence(timeout: 3))
        app.buttons["写一条收听笔记"].tap()
        app.buttons["返回电台"].tap()
        XCTAssertTrue(app.staticTexts["午夜爵士"].waitForExistence(timeout: 3))
    }
}

extension Navigation {
    @MainActor
    func testBackAndReset() {
        let app = XCUIApplication()
        app.launch()
        let radio = app.cells.containing(.staticText, identifier: "Radio").firstMatch
        XCTAssertTrue(radio.waitForExistence(timeout: 8))
        let idle = app.staticTexts.matching(identifier: "未创建")
        let originalCount = idle.count
        radio.buttons["打开"].tap()
        // 列表插入当前页会改变滚动位置。先等待导航交付，再操作真正可见的按钮。
        let writeNote = app.buttons["写一条收听笔记"]
        if !writeNote.waitForExistence(timeout: 3) || !writeNote.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(writeNote.waitForExistence(timeout: 3))
        writeNote.tap()
        XCTAssertTrue(app.staticTexts["第 1 次打开"].waitForExistence(timeout: 4))
        app.buttons["上一页"].tap()
        XCTAssertTrue(app.buttons["写一条收听笔记"].waitForExistence(timeout: 3))
        let reset = app.buttons["重置登录会话"]
        if !reset.isHittable {
            app.swipeUp(velocity: .slow)
        }
        reset.tap()
        let gone = expectation(
            for: NSPredicate(format: "exists == false"),
            evaluatedWith: app.buttons["写一条收听笔记"]
        )
        wait(for: [gone], timeout: 4)
        app.swipeDown()
        XCTAssertEqual(idle.count, originalCount)
    }
}

extension Navigation {
    @MainActor
    func testUnloadEnableAndPressure() {
        let app = XCUIApplication()
        app.launch()
        let notes = app.cells.containing(.staticText, identifier: "Notes").firstMatch
        let wallet = app.cells.containing(.staticText, identifier: "Wallet").firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 8))
        notes.buttons["打开"].tap()
        XCTAssertTrue(app.staticTexts["第 1 次打开"].waitForExistence(timeout: 4))
        wallet.buttons["打开"].tap()
        // SwiftUI List 会按可见区域创建行，小屏幕上先滚动到操作区，再返回模块列表。
        XCTAssertTrue(app.buttons["收听会员电台"].waitForExistence(timeout: 4))
        let pressure = app.buttons["模拟内存警告"]
        if !pressure.isHittable {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(pressure.waitForExistence(timeout: 3))
        pressure.tap()
        if !notes.buttons["模块管理"].isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(notes.staticTexts["未创建"].waitForExistence(timeout: 3))
        // 旧版 XCTest 对滚动后重建的 SwiftUI Menu 可能返回无效命中点。
        // 按当前 Notes 行内菜单的实时中心点击，随后验证真正出现了卸载操作。
        let menu = notes.buttons["模块管理"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["安全卸载"].waitForExistence(timeout: 3))
        app.buttons["安全卸载"].tap()
        XCTAssertTrue(notes.buttons["启用"].waitForExistence(timeout: 3))
        notes.buttons["启用"].tap()
        notes.buttons["打开"].tap()
        XCTAssertTrue(app.staticTexts["第 1 次打开"].waitForExistence(timeout: 3))
    }
}

extension Navigation {
    /// 真正让模拟器应用进入后台再激活，确认窗口事件不会清空页面或再次触发子应用进入。
    @MainActor
    func testSceneRoundTripKeepsCurrentPage() {
        let app = XCUIApplication()
        app.launch()
        let notes = app.cells.containing(.staticText, identifier: "Notes").firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 8))
        notes.buttons["打开"].tap()
        let firstVisit = app.staticTexts["第 1 次打开"]
        XCTAssertTrue(firstVisit.waitForExistence(timeout: 4))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            app.wait(for: .runningBackground, timeout: 5)
                || app.state == .runningBackgroundSuspended
        )
        app.activate()
        XCTAssertTrue(firstVisit.waitForExistence(timeout: 5))
        let foreground = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "返回前台"))
            .firstMatch
        if !foreground.exists {
            app.swipeUp()
        }
        XCTAssertTrue(foreground.waitForExistence(timeout: 4))
    }
}

extension Navigation {
    /// 直接向目标应用交付 URL，验证真实注册记录、宿主来源配置和目标页注入。
    /// 系统选择打开方式的确认弹窗由用户控制，不属于框架的导航行为。
    @MainActor
    func testExternalNoteLink() throws {
        guard #available(iOS 16.4, *) else {
            throw XCTSkip("当前系统不支持通过 XCUIApplication 交付 URL")
        }
        let app = XCUIApplication()
        // open 自带启动行为。明确终止上一条用例的进程，避免 URL 落到正在重建的旧窗口。
        if app.state != .notRunning {
            app.terminate()
        }
        let title = "Note-" + UUID().uuidString.prefix(8)
        let url = try XCTUnwrap(URL(string: "modora-demo://notes/draft/\(title)"))
        app.open(url)
        let page = app.staticTexts["收听笔记 · \(title)"]
        XCTAssertTrue(page.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["返回电台"].exists)
    }
}

extension Navigation {
    /// 使用真实 URL 分发验证冷启动和已有窗口，避免只在单元测试里调用解析器。
    @MainActor
    func testDeepLinkColdAndWarm() throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("系统未提供 XCUIApplication.open") }
        let app = XCUIApplication()
        app.terminate()
        for (path, title) in [
            ("draft?title=Hello%20World", "Hello World"), ("draft/Again", "Again")
        ] {
            app.open(try XCTUnwrap(URL(string: "modora-demo://notes/" + path)))
            XCTAssertTrue(app.staticTexts["收听笔记 · " + title].waitForExistence(timeout: 8))
        }
    }
}

extension Navigation {
    @MainActor
    func testSharedLogin() {
        let app = XCUIApplication()
        app.launch()
        let example = app.buttons["共享登录示例"]
        XCTAssertTrue(example.waitForExistence(timeout: 8))
        if !example.isHittable { app.swipeUp(velocity: .slow) }
        example.tap()
        let login = app.buttons["模拟登录成功"]
        XCTAssertTrue(login.waitForExistence(timeout: 6))
        login.tap()
        XCTAssertTrue(app.staticTexts["登录 1 次，成功 2 项"].waitForExistence(timeout: 6))
    }
}

extension Navigation {
    /// 使用系统栈侧的适配器打开真实业务路由，验证受保护草稿返回时恢复电台。
    @MainActor
    func testSystemNavigationAdapter() {
        let app = XCUIApplication()
        app.launchArguments.append("--navigation-adapter")
        app.launch()
        let open = app.buttons["打开电台"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
        let write = app.buttons["写一条收听笔记"]
        guard write.waitForExistence(timeout: 5) else {
            XCTFail(app.debugDescription)
            return
        }
        write.tap()
        let back = app.buttons["审核并返回"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        guard write.waitForExistence(timeout: 5) else {
            XCTFail(app.debugDescription)
            return
        }
    }
}
