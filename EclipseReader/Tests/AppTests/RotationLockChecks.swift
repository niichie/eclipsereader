import XCTest
import SwiftUI
@testable import EclipseReader

/// Asks iOS itself whether the reader's rotation lock took: `effectiveGeometry.isInterfaceOrientationLocked`
/// is the system's own answer, so this works even on simulators that never turn the app.
@MainActor
final class RotationLockChecks: XCTestCase {
    private var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    private func systemLocked(after seconds: Double = 1.5) async throws -> Bool {
        try await Task.sleep(for: .seconds(seconds))
        guard #available(iOS 26.0, *), let scene else { return false }
        return scene.effectiveGeometry.isInterfaceOrientationLocked
    }

    func testTheSystemReportsTheLock() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("The lock preference is iOS 26+") }
        let scene = try XCTUnwrap(scene)
        let root = try XCTUnwrap(scene.keyWindow?.rootViewController)
        print("CHECK|lock|start orientation \(scene.effectiveGeometry.interfaceOrientation.rawValue) locked \(scene.effectiveGeometry.isInterfaceOrientationLocked)")

        // The reader opens in a window of its own, the way readerCover shows it.
        let reader = ReaderHostingController(rootView: AnyView(Color.black.ignoresSafeArea()))
        ReaderWindows.show(reader, in: scene)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(ReaderWindows.isShowing)
        XCTAssertTrue(reader.view.window?.isKeyWindow == true, "the reader's window takes over")
        // The reader must actually cover the screen: an empty reader window takes every tap.
        let window = try XCTUnwrap(reader.view.window)
        print("CHECK|lock|reader frame \(reader.view.frame) in window \(window.bounds), screen \(scene.coordinateSpace.bounds)")
        XCTAssertEqual(window.bounds.size, scene.coordinateSpace.bounds.size, "the reader's window fills the screen")
        XCTAssertEqual(reader.view.frame, window.bounds, "the reader fills its window")
        XCTAssertEqual(reader.view.transform, .identity)
        let hit = window.hitTest(CGPoint(x: window.bounds.midX, y: window.bounds.midY), with: nil)
        XCTAssertTrue(hit?.isDescendant(of: reader.view) == true, "a tap in the middle reaches the reader")
        OrientationLock.hold()
        let inReader = try await systemLocked()
        print("CHECK|lock|held in the reader's window: \(inReader)")
        OrientationLock.release()
        let releasedReader = try await systemLocked()
        print("CHECK|lock|released in the reader's window: \(releasedReader)")
        OrientationLock.hold()
        ReaderWindows.close(reader)
        let afterClose = try await systemLocked()
        print("CHECK|lock|after closing a locked reader: \(afterClose)")
        XCTAssertFalse(ReaderWindows.isShowing)
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertTrue(window.isHidden, "the closed reader's window is gone and can't take taps")
        XCTAssertTrue(root.view.window?.isKeyWindow == true, "the app's window is back in charge")

        XCTAssertTrue(inReader, "iOS didn't lock rotation while the reader was showing")
        XCTAssertFalse(releasedReader, "the lock stayed on after release")
        XCTAssertFalse(afterClose, "closing the reader didn't let go of the lock")
        XCTAssertEqual(OrientationLock.mask, .all)
    }
}
