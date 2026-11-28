import XCTest

/// Uses the app the way a person does, with everything live (launch card, recommendation shelves,
/// Popular, search), looking for crashes. The other UI tests switch those live parts off.
/// If the app dies, the device-checks workflow prints the simulator's crash report.
final class LiveSoakUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testLibraryShelvesSearchAndTabsStayUp() {
        let app = XCUIApplication()
        // A demo library (no network refresh of it), but the launch card, shelves and Browse are live.
        app.launchArguments = ["--demo-library", "-homeSetupDone", "YES"]
        app.launch()
        let started = Date()
        func alive(_ step: String) {
            print("CHECK|soak|\(step) at \(Int(Date().timeIntervalSince(started)))s state=\(app.state.rawValue)")
            XCTAssertEqual(app.state, .runningForeground, "The app stopped during: \(step)")
        }
        func tab(_ name: String) {
            let phone = app.buttons["tab-\(name)"]
            (phone.exists ? phone : app.tabBars.buttons[name]).tap()
        }
        XCTAssertTrue(app.buttons["chapterBrowser"].waitForExistence(timeout: 15))
        alive("launch")
        // Let the launch card and shelves load, scrolling as people do.
        for round in 0..<3 {
            sleep(6)
            app.swipeUp(); app.swipeUp()
            sleep(2)
            app.swipeDown(); app.swipeDown(); app.swipeDown()
            alive("library scroll \(round)")
        }
        // Pull to refresh at the top.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        sleep(8)
        alive("pull to refresh")
        // A recommendation's long-press menu: search every site for it.
        app.swipeUp()
        let find = app.buttons["Find on…"]
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'discover-'"))
        if cards.count > 0 {
            cards.element(boundBy: 0).press(forDuration: 1.2)
            if find.waitForExistence(timeout: 3) {
                find.tap()
                let every = app.buttons["Every site"]
                if every.waitForExistence(timeout: 3) { every.tap() }
                sleep(20)
                alive("search from a recommendation")
                app.swipeDown(velocity: .fast)
                sleep(2)
            } else {
                app.tap()
            }
        }
        alive("after recommendation")
        for name in ["Updates", "History", "Browse", "Settings", "Library", "Browse", "Library"] {
            tab(name)
            sleep(name == "Browse" ? 10 : 3)
            app.swipeUp()
            sleep(1)
            alive("tab \(name)")
        }
        // Idle on the library for a while, as in the reported crash.
        app.swipeDown(); app.swipeDown(); app.swipeDown()
        sleep(30)
        alive("idle on library")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(5)
        alive("landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(5)
        alive("portrait")
    }
}
