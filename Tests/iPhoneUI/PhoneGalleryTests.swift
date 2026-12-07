import XCTest

final class PhoneGalleryTests: XCTestCase {
    func testBrowseReviewAndReopen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { attach(app, "结束画面") }
        XCTAssertTrue(app.buttons["打开 iCloud 云盘文件夹"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["打开硬盘或本机文件夹"].exists)
        attach(app, "打开图库")
        app.buttons["浏览示例"].tap()

        let movie = app.buttons["海岸短片.mov"]
        XCTAssertTrue(movie.waitForExistence(timeout: 30))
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
        app.buttons["返回图库"].tap()
        XCTAssertTrue(app.buttons["resume-position"].waitForExistence(timeout: 5))
        app.tabBars.buttons["整理"].tap()
        app.buttons["收藏"].tap()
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

    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
