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
        var chain: [String] = []
        var asked: UIViewController? = root
        while let current = asked, chain.count < 6 {
            chain.append(String(describing: type(of: current)).prefix(60).description)
            asked = current.childForInterfaceOrientationLock
        }
        print("CHECK|lock|asked chain: \(chain.joined(separator: " → ")) | children: \(root.children.map { String(describing: type(of: $0)).prefix(50) })")
        print("CHECK|lock|root \(String(describing: type(of: root)).prefix(40)) orientation \(scene.effectiveGeometry.interfaceOrientation.rawValue) locked \(scene.effectiveGeometry.isInterfaceOrientationLocked)")

        OrientationLock.hold()
        print("CHECK|lock|while held the root hands the question to: \(root.childForInterfaceOrientationLock.map { String(describing: type(of: $0)) } ?? "nobody (answers itself)")")
        let askedBefore = OrientationLock.rootAsked
        let onLibrary = try await systemLocked()
        print("CHECK|lock|iOS asked the root \(OrientationLock.rootAsked - askedBefore) times after the lock")
        print("CHECK|lock|held on the library: \(onLibrary), root answers \(root.prefersInterfaceOrientationLocked), mask \(root.supportedInterfaceOrientations.rawValue)")
        OrientationLock.release()
        let releasedLibrary = try await systemLocked()
        print("CHECK|lock|released on the library: \(releasedLibrary)")

        // The reader is shown full screen over the library, the way readerCover shows it.
        let reader = ReaderHostingController(rootView: AnyView(Color.black.ignoresSafeArea()))
        reader.modalPresentationStyle = .fullScreen
        var top = root
        while let next = top.presentedViewController { top = next }
        top.present(reader, animated: false)
        try await Task.sleep(for: .seconds(1))
        OrientationLock.hold()
        let inReader = try await systemLocked()
        print("CHECK|lock|held in the reader: \(inReader)")
        OrientationLock.release()
        let releasedReader = try await systemLocked()
        print("CHECK|lock|released in the reader: \(releasedReader)")
        reader.dismiss(animated: false)
        try await Task.sleep(for: .seconds(0.5))

        XCTAssertTrue(onLibrary, "iOS didn't lock rotation when asked from the library")
        XCTAssertFalse(releasedLibrary, "the lock stayed on after release")
        XCTAssertTrue(inReader, "iOS didn't lock rotation while the reader was showing")
        XCTAssertFalse(releasedReader, "the lock stayed on after leaving it in the reader")
        XCTAssertEqual(root.supportedInterfaceOrientations, .all, "the library turns freely again")
        XCTAssertNotNil(root.childForInterfaceOrientationLock, "SwiftUI's own hand-off is back once released")
    }
}
