import SwiftUI
import UIKit
import ObjectiveC

@main
struct EclipseReaderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = LibraryModel()
    @Environment(\.scenePhase) private var phase
    @AppStorage("appLock") private var appLock = false
    /// Locked at launch and whenever the app goes to the background (when the lock is on).
    @State private var locked = UserDefaults.standard.bool(forKey: "appLock")
    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--reader-regression") {
                    ReaderView(chapter: ReaderTestFixture.chapter)
                } else { RootView() }
                #else
                RootView()
                #endif
            }.environmentObject(model)
                .overlay {
                    if locked && appLock {
                        LockScreen { withAnimation(.easeOut(duration: 0.25)) { locked = false } }
                            .transition(.opacity)
                    }
                }
                .preferredColorScheme(.dark)
                .tint(.white)
                // Files and the share sheet can hand CBZ/ZIP/PDF files straight to the library.
                .onOpenURL { url in
                    // eclipsereader://open?url=https://… (Safari bookmarklet, Shortcuts, share sheet):
                    // opens that page in the in-app browser, ready to add.
                    if url.scheme == "eclipsereader" {
                        if let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value,
                           let target = WebLink.parse(raw) {
                            model.incoming = BrowseTarget(url: target)
                        }
                        return
                    }
                    guard url.isFileURL else { return }
                    Task { do { _ = try await model.importFiles([url], copy: true) } catch { model.error = error.localizedDescription } }
                }
                .onChange(of: phase) { _, phase in
                    if phase != .active { model.settleReadUndo(); model.save(); StateWriter.flush() }
                    if phase == .background && model.state.notifyNew == true { ChapterAlerts.schedule() }
                    if phase == .background && appLock { locked = true; model.showHidden = false }
                    if phase == .active { AutoBackup.runIfDue(model) }
                    if phase == .active || phase == .background { Task { await model.syncPositions() } }
                    if phase == .active { Task { await model.checkForUpdates() } }
                    if phase == .background { Task { try? await model.pipeline.cache.prune() } }
                }
        }
        // iOS wakes the app every few hours (when alerts are on) to look for new chapters.
        .backgroundTask(.appRefresh(ChapterAlerts.refreshID)) {
            await LibraryModel.backgroundRefresh()
        }
    }
}

/// Answers which orientations the app may turn to, so the reader can hold the screen still.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        CrashReports.shared.start()
        return true
    }
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}

/// The reader's rotation lock: holds whichever way the screen faces now, until released.
@MainActor enum OrientationLock {
    static private(set) var mask: UIInterfaceOrientationMask = .all
    private static var scene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
    /// The reader wants the lock on (it stays wanted while the lock is re-picked after a fold).
    private static var wanted = false
    private static var rehold: Task<Void, Never>?

    static func hold() {
        wanted = true
        rehold?.cancel(); rehold = nil
        guard let scene else { return }
        mask = switch scene.effectiveGeometry.interfaceOrientation {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        default: .all
        }
        heldScreen = scene.screen.nativeBounds.size
        refresh(scene)
    }
    /// The physical screen the lock was taken on (its pixel size never changes with rotation).
    private static var heldScreen: CGSize = .zero
    static func release() {
        wanted = false
        rehold?.cancel(); rehold = nil
        guard mask != .all else { return }
        mask = .all
        if let scene { refresh(scene) }
    }
    /// Folding or unfolding the Duo moves the app to the other screen. "Portrait" on the front screen
    /// is sideways on the inner one, so holding the old orientation would turn the page on its side.
    /// Instead let go, let the new screen settle the way the phone is held, and hold that — once.
    /// Only a change of physical screen counts (its pixel size), never the window resizing, so this
    /// can't loop.
    static func screenMayHaveChanged() {
        guard wanted, mask != .all, rehold == nil, let scene else { return }
        let now = scene.screen.nativeBounds.size
        guard isDifferentScreen(from: heldScreen, to: now) else { return }
        repick(scene)
    }
    static func repick(_ scene: UIWindowScene) {
        mask = .all
        refresh(scene)
        rehold = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, wanted, mask == .all else { rehold = nil; return }
            hold()
        }
    }
    /// A size change that isn't just the same screen turned (width and height swapped).
    static func isDifferentScreen(from old: CGSize, to new: CGSize) -> Bool {
        guard old.width > 0, old.height > 0, new.width > 0, new.height > 0 else { return false }
        let a = [old.width, old.height].sorted(), b = [new.width, new.height].sorted()
        return abs(a[0] - b[0]) > 24 || abs(a[1] - b[1]) > 24
    }
    /// What the lock is holding, for the reader's message.
    static var heldName: String {
        if mask == .all { return "place" }
        return mask == .portrait || mask == .portraitUpsideDown ? "portrait" : "landscape"
    }
    /// Whether iOS reports the screen as locked right now (iOS 26+), for the reader's message and checks.
    static var systemLocked: Bool? {
        guard #available(iOS 26.0, *), let scene else { return nil }
        return scene.effectiveGeometry.isInterfaceOrientationLocked
    }
    /// Tells every screen in every window to re-ask (the reader has a window of its own).
    private static func refresh(_ scene: UIWindowScene) {
        func visit(_ controller: UIViewController, depth: Int) {
            guard depth < 12 else { return }
            controller.setNeedsUpdateOfSupportedInterfaceOrientations()
            if #available(iOS 26.0, *) { controller.setNeedsUpdateOfPrefersInterfaceOrientationLocked() }
            controller.children.forEach { visit($0, depth: depth + 1) }
            if let presented = controller.presentedViewController, presented.presentingViewController === controller {
                visit(presented, depth: depth + 1)
            }
        }
        for window in scene.windows { if let root = window.rootViewController { visit(root, depth: 0) } }
    }
}
