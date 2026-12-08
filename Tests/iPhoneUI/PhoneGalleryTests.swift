import XCTest

final class PhoneGalleryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testBrowseReviewAndReopen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { attach(app, "结束画面") }
        XCTAssertTrue(app.buttons["打开 iCloud 云盘文件夹"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["打开硬盘或本机文件夹"].exists)
        attach(app, "打开图库")
        openDemo(in: app)

        let movie = app.buttons["海岸短片.mov"]
        XCTAssertTrue(movie.waitForExistence(timeout: 30), app.debugDescription)
        let navigationBar = app.navigationBars.firstMatch
        let firstRowInView = NSPredicate { _, _ in
            movie.isHittable && movie.frame.minY >= navigationBar.frame.maxY - 2
                && movie.frame.minX >= 0 && movie.frame.maxX <= app.frame.maxX
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: firstRowInView, object: app)], timeout: 8), .completed,
            "first tile \(movie.frame), navigation bar \(navigationBar.frame)")
        attach(app, "示例网格")
        movie.tap()
        let summary = app.staticTexts["video-summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "正在播放"), object: summary)
        XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 8), .completed)
        let resolution = NSPredicate(format: "label CONTAINS %@", "×")
        let ready = XCTNSPredicateExpectation(predicate: resolution, object: summary)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
        attach(app, "视频预览")
        app.buttons["收藏"].tap()
        returnToGallery(in: app)
        app.tabBars.buttons["整理"].tap()
        let favorites = app.buttons["收藏"]
        XCTAssertTrue(favorites.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        favorites.tap()
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        app.tabBars.buttons["文件夹"].tap()
        app.buttons["海岸"].tap()
        XCTAssertTrue(app.buttons["暮色灯塔.jpg"].waitForExistence(timeout: 8))
        app.tabBars.buttons["文件夹"].tap()
        app.buttons["切换图库"].tap()
        app.buttons["关闭图库"].tap()
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "recent-")).firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 8))
        recent.tap()
        XCTAssertTrue(app.buttons["暮色灯塔.jpg"].waitForExistence(timeout: 12))
        let options = app.buttons["图库选项"]
        XCTAssertTrue(options.exists)
        // Tap where the control is actually drawn after reconstructing the library view.
        let frame = options.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        attach(app, "重开后的文件夹")
        origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        app.buttons["设置"].tap()
        let backup = app.buttons["备份索引与整理记录"]
        XCTAssertTrue(backup.waitForExistence(timeout: 8), app.debugDescription)
        backup.tap()
        XCTAssertTrue(app.buttons["share-export"].waitForExistence(timeout: 10))
    }

    func testSwipeToBrowseReviewRestoreAndUndo() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        openDemo(in: app)
        let folders = app.tabBars.buttons["文件夹"]
        XCTAssertTrue(folders.waitForExistence(timeout: 15))
        folders.tap()
        app.buttons["全部媒体"].tap()

        let lamp = "暮色灯塔.jpg"
        let lake = "冰湖独舟.jpg"
        let grid = app.scrollViews["photo-grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        grid.swipeUp()
        XCTAssertTrue(app.buttons["午后回廊.jpg"].isHittable)
        grid.swipeDown()
        let tile = app.buttons[lamp]
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.tap()
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        func drag(_ dx: CGFloat, _ dy: CGFloat) {
            center.press(forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: dx, dy: dy)),
                         withVelocity: .slow, thenHoldForDuration: 0.18)
        }
        func expectPhoto(_ name: String, line: UInt = #line) {
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 6), app.debugDescription, line: line)
        }
        func expectReceipt(_ action: String, _ name: String, line: UInt = #line) {
            let receipt = app.staticTexts["review-feedback"]
            let text = NSPredicate(format: "label == %@", action + " · " + name)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: text, object: receipt)], timeout: 6),
                           .completed, app.debugDescription, line: line)
        }

        expectPhoto(lamp)
        drag(0, -105)
        expectPhoto(lamp) // Vertical marking requires review mode.
        for _ in 0..<2 {
            drag(-135, 0)
            expectPhoto(lake)
            drag(135, 0)
            expectPhoto(lamp)
        }
        drag(135, 0)
        expectPhoto("海岸短片.mov")
        drag(-135, 0)
        expectPhoto(lamp)
        app.descendants(matching: .any)["review-mode"].tap()
        center.doubleTap()
        drag(-135, 0)
        drag(0, -105)
        expectPhoto(lamp)
        center.doubleTap()
        drag(-30, 0)
        drag(0, -35)
        drag(45, -45)
        expectPhoto(lamp)
        XCTAssertEqual(app.staticTexts["review-feedback"].label, "上滑待删除 · 下滑保留")

        drag(0, -105)
        expectPhoto(lake)
        expectReceipt("已加入待删除", lamp)
        drag(0, 105)
        expectReceipt("已保留", lake)
        app.buttons["撤销"].tap()
        expectPhoto(lake)
        expectReceipt("已撤销", lake)
        returnToGallery(in: app)
        app.tabBars.buttons["整理"].tap()
        let pending = app.buttons["待删除"]
        XCTAssertTrue(pending.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        pending.tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 8))
        tile.tap()
        expectPhoto(lamp)
        XCTAssertTrue(app.buttons["恢复标记"].isEnabled)
        drag(0, -105)
        XCTAssertTrue(app.buttons["返回图库"].waitForNonExistence(timeout: 8))
        expectReceipt("已移出待删除", lamp)
        XCTAssertFalse(tile.exists)
        app.buttons["撤销"].tap()
        expectPhoto(lamp)
        expectReceipt("已撤销", lamp)
        app.buttons["恢复标记"].tap()
        XCTAssertTrue(app.buttons["返回图库"].waitForNonExistence(timeout: 8))
        attach(app, "恢复最后一项后可直接撤销")
    }

    func testSystemFolderPicker() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { attach(app, "文件夹选择器") }
        for title in ["打开硬盘或本机文件夹", "打开 iCloud 云盘文件夹"] {
            let open = app.buttons[title]
            XCTAssertTrue(open.waitForExistence(timeout: 10))
            open.tap()
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel", "关闭", "Close"])).firstMatch
            // Files starts its document provider out of process on a fresh simulator.
            guard cancel.waitForExistence(timeout: 30) else {
                XCTFail("系统文件选择器未就绪。\n" + app.debugDescription)
                return
            }
            attach(app, title)
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
        }
    }

    private func openDemo(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let demo = app.buttons["浏览示例"]
        XCTAssertTrue(demo.wait(for: \.isHittable, toEqual: true, timeout: 15), app.debugDescription, file: file, line: line)
        demo.tap()
        XCTAssertTrue(app.tabBars.buttons["图库"].waitForExistence(timeout: 45), app.debugDescription, file: file, line: line)
    }

    private func returnToGallery(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let back = app.buttons["返回图库"]
        back.tap()
        // The tab bar is exposed to accessibility before the full-screen viewer finishes dismissing.
        XCTAssertTrue(back.waitForNonExistence(timeout: 10), app.debugDescription, file: file, line: line)
        let resume = app.buttons["resume-position"]
        XCTAssertTrue(resume.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription, file: file, line: line)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
