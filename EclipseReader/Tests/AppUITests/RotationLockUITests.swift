import XCTest

/// The reader's Rotate button must actually hold the screen still when the phone turns,
/// and turning must work again once it's switched off.
final class RotationLockUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testRotateButtonHoldsTheReaderStill() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--demo-library"]
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.buttons["chapterBrowser"].waitForExistence(timeout: 15))
        // Baseline: does the library itself turn on this simulator, and how do frames report it?
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        print("CHECK|rotation|library landscape window=\(app.windows.firstMatch.frame) app=\(app.frame) browser=\(app.buttons["chapterBrowser"].frame)")
        let turnedLibrary = app.windows.firstMatch.frame
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        print("CHECK|rotation|library portrait window=\(app.windows.firstMatch.frame) app=\(app.frame) browser=\(app.buttons["chapterBrowser"].frame)")
        let rotates = turnedLibrary.width > turnedLibrary.height

        let card = app.buttons.matching(identifier: "series-Moonlit Blade").firstMatch
        for _ in 0..<8 where !(card.exists && card.isHittable) { app.swipeUp() }
        XCTAssertTrue(card.exists && card.isHittable)
        card.tap()
        let resume = app.buttons["seriesContinue"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()

        let lock = app.buttons["rotationLock"]
        let close = app.buttons["Close reader"]
        let opened = close.waitForExistence(timeout: 6)
        print("CHECK|rotation|reader open=\(opened)")
        if !lock.waitForExistence(timeout: 3) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        if !lock.waitForExistence(timeout: 4) {
            for line in app.debugDescription.split(separator: "\n") where line.contains("Button") || line.contains("Window") {
                print("CHECK|rotation|tree|\(line.trimmingCharacters(in: .whitespaces).prefix(200))")
            }
        }
        XCTAssertTrue(opened, "The reader didn't open from the series page")
        XCTAssertTrue(lock.exists)
        func controls() {
            if !lock.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); sleep(1) }
        }
        func turn(_ orientation: UIDeviceOrientation) -> CGRect {
            XCUIDevice.shared.orientation = orientation
            sleep(3)
            print("CHECK|rotation|turned \(orientation.rawValue): window=\(app.windows.firstMatch.frame) close=\(close.frame) lock=\(lock.frame)")
            return app.windows.firstMatch.frame
        }
        sleep(1)
        print("CHECK|rotation|portrait \(app.windows.firstMatch.frame) lock=\(lock.label)")

        // Some simulators (the Duo's front screen) don't turn apps at all; then only check that
        // the button switches the lock on and off.
        guard rotates else {
            lock.tap(); sleep(1)
            XCTAssertEqual(lock.label, "Unlock rotation")
            controls(); lock.tap(); sleep(1)
            XCTAssertEqual(lock.label, "Lock rotation")
            print("CHECK|rotation|this simulator doesn't turn apps; checked the button only")
            return
        }
        // Unlocked first: the reader follows the phone.
        let free = turn(.landscapeLeft)
        print("CHECK|rotation|unlocked, turned: \(free)")
        XCTAssertGreaterThan(free.width, free.height, "The reader didn't turn with rotation unlocked")
        _ = turn(.portrait)

        // Locked: turning the phone leaves the reader as it was.
        controls()
        lock.tap()
        sleep(1)
        print("CHECK|rotation|after tapping lock=\(lock.label)")
        let locked = turn(.landscapeLeft)
        print("CHECK|rotation|locked, turned: \(locked)")
        XCTAssertGreaterThan(locked.height, locked.width, "The reader turned to landscape while rotation was locked")

        // Unlocked again: it follows the phone again.
        _ = turn(.portrait)
        controls()
        lock.tap()
        sleep(1)
        print("CHECK|rotation|after tapping again lock=\(lock.label)")
        let again = turn(.landscapeLeft)
        print("CHECK|rotation|unlocked again, turned: \(again)")
        XCTAssertGreaterThan(again.width, again.height, "The reader didn't turn after rotation was unlocked")
    }
}
