import XCTest

final class LibraryUITests: XCTestCase {
    @MainActor
    func testReaderFitsAtLaunchAndPreservesPageWhileRotating() {
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        let app = XCUIApplication()
        for (pose, style) in [(UIDeviceOrientation.landscapeLeft, "--slide"), (.landscapeRight, "--curl")] {
            device.orientation = pose
            app.launchArguments = ["--reader-regression", style]
            app.launch()
            let counter = app.staticTexts["logicalPage"]
            XCTAssertTrue(counter.waitForExistence(timeout: 15))
            let first = app.descendants(matching: .any)["art-0"].firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            let art = first.frame
            XCTAssertGreaterThan(art.width, 2)
            XCTAssertGreaterThan(art.height, 2)
            let window = app.windows.firstMatch.frame
            XCTAssertTrue(window.insetBy(dx: -2, dy: -2).contains(first.frame))
            let second = app.descendants(matching: .any)["art-1"].firstMatch
            if second.exists && window.contains(second.frame) && second.frame.width > 2 {
                XCTAssertGreaterThan(first.frame.midX, second.frame.midX)
                XCTAssertEqual(first.frame.minX, second.frame.maxX, accuracy: 2)
            }
            let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let from = center.withOffset(CGVector(dx: window.width * 0.28, dy: 0))
            let to = center.withOffset(CGVector(dx: -window.width * 0.28, dy: 0))
            // The manga fixture uses the default rightward swipe to advance.
            to.press(forDuration: 0.03, thenDragTo: from)
            let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", "Page 1 of 8"), object: counter)
            let turned = XCTWaiter.wait(for: [advanced], timeout: 5)
            if turned != .completed {
                print("CHECK|rotate|\(style) did not turn: label=\(counter.label) window=\(window)")
                for line in app.debugDescription.split(separator: "\n") where line.contains("art-") || line.contains("Page") || line.contains("Other") && line.contains("identifier") {
                    print("CHECK|rotate|tree|\(line.trimmingCharacters(in: .whitespaces).prefix(220))")
                }
            }
            XCTAssertEqual(turned, .completed)
            let landed = counter.label
            XCTAssertTrue(["Page 2 of 8", "Page 3 of 8"].contains(landed))
            device.orientation = .portrait
            XCTAssertEqual(counter.label, landed)
            // After turning the phone, reading on must keep going forward: no snapping back to
            // the page that was showing when the phone turned.
            sleep(2)
            let portraitWindow = app.windows.firstMatch.frame
            let pFrom = center.withOffset(CGVector(dx: portraitWindow.width * 0.28, dy: 0))
            let pTo = center.withOffset(CGVector(dx: -portraitWindow.width * 0.28, dy: 0))
            func pageNumber() -> Int { Int(counter.label.split(separator: " ").dropFirst().first ?? "0") ?? 0 }
            let before = pageNumber()
            for _ in 0..<2 { pTo.press(forDuration: 0.03, thenDragTo: pFrom); sleep(1) }
            let after = pageNumber()
            sleep(3)
            print("CHECK|rotate|\(style) after rotation: \(before) -> \(after) -> \(pageNumber())")
            XCTAssertGreaterThan(after, before, "Swiping after turning the phone didn't move forward")
            XCTAssertEqual(pageNumber(), after, "The reader jumped back after turning the phone")
            let snapshot = XCTAttachment(screenshot: app.screenshot())
            snapshot.name = "Reader after rotation \(style)"
            snapshot.lifetime = .keepAlways
            add(snapshot)
            app.terminate()
        }
    }
    @MainActor
    func testLibraryAndSettingsSurviveRotation() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--demo-library"] // Disables automatic network refresh, never changes source data.
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(reveal("chapterBrowser", in: app))
        // The phone tab bar sits along the bottom in both orientations.
        let settingsTab = tab("Settings", in: app)
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(settingsTab.frame.midY, app.windows.firstMatch.frame.height * 0.8)
        settingsTab.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        let landscapeTab = tab("Settings", in: app)
        XCTAssertGreaterThan(landscapeTab.frame.midY, app.windows.firstMatch.frame.height * 0.75)
        let downloads = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Downloads")).firstMatch
        for _ in 0..<6 {
            if downloads.exists && downloads.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(downloads.exists && downloads.isHittable)
        downloads.tap()
        let clearCache = app.buttons["Clear temporary images"]
        for _ in 0..<6 {
            if clearCache.waitForExistence(timeout: 2), clearCache.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(clearCache.exists && clearCache.isHittable)
        XCUIDevice.shared.orientation = .portrait
        tab("Library", in: app).tap()
        XCTAssertTrue(reveal("chapterBrowser", in: app))
        // Opening the series covers the library with its page.
        app.buttons["chapterBrowser"].tap()
        let covered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == false"), object: app.buttons["chapterBrowser"])
        XCTAssertEqual(XCTWaiter.wait(for: [covered], timeout: 5), .completed)
        app.terminate()
        app.launch()
        XCTAssertTrue(reveal("chapterBrowser", in: app))
    }
    /// The cover grid sits below the home's rows and is built as you scroll to it.
    @MainActor
    private func reveal(_ id: String, in app: XCUIApplication) -> Bool {
        let button = app.buttons[id]
        if button.waitForExistence(timeout: 8), button.isHittable { return true }
        for _ in 0..<5 {
            app.swipeUp()
            if button.waitForExistence(timeout: 1), button.isHittable { return true }
        }
        return button.exists
    }
    @MainActor
    private func tab(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let phone = app.buttons["tab-\(name)"]
        return phone.exists ? phone : app.tabBars.buttons[name]
    }
}
