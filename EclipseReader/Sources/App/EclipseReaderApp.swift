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
                    if phase != .active { model.save() }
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
    static private(set) var mask: UIInterfaceOrientationMask = .all {
        didSet { heldMask = mask.rawValue }
    }
    /// The same mask, readable from the Objective-C answers below without an actor hop.
    nonisolated(unsafe) private static var heldMask: UInt = UIInterfaceOrientationMask.all.rawValue
    nonisolated(unsafe) private static var answered = Set<ObjectIdentifier>()
    /// How many times iOS has asked the root screen about the lock (for the hosted check).
    nonisolated(unsafe) static var rootAsked = 0

    /// iOS 26+ asks the window's root screen whether to lock rotation (prefersInterfaceOrientationLocked);
    /// asking from a presented screen is ignored on resizable screens like the Duo's inner display.
    /// SwiftUI owns that root screen, so its class is taught to answer: while the reader holds the lock
    /// it says "locked" and lists only the held orientation; otherwise it gives SwiftUI's own answer.
    /// Only those two Objective-C getters are touched; nothing else about the screen changes.
    static func answerFromRoot(_ root: UIViewController) {
        let type: AnyClass = Swift.type(of: root)
        guard answered.insert(ObjectIdentifier(type)).inserted else { return }

        let maskSelector = #selector(getter: UIViewController.supportedInterfaceOrientations)
        typealias MaskGetter = @convention(c) (AnyObject, Selector) -> UInt
        if let method = class_getInstanceMethod(type, maskSelector) {
            let original = unsafeBitCast(method_getImplementation(method), to: MaskGetter.self)
            let answer: @convention(block) (AnyObject) -> UInt = { me in
                heldMask == UIInterfaceOrientationMask.all.rawValue ? original(me, maskSelector) : heldMask
            }
            class_replaceMethod(type, maskSelector, imp_implementationWithBlock(answer), method_getTypeEncoding(method))
        }
        if #available(iOS 26.0, *) {
            let lockSelector = #selector(getter: UIViewController.prefersInterfaceOrientationLocked)
            typealias LockGetter = @convention(c) (AnyObject, Selector) -> Bool
            if let method = class_getInstanceMethod(type, lockSelector) {
                let original = unsafeBitCast(method_getImplementation(method), to: LockGetter.self)
                let answer: @convention(block) (AnyObject) -> Bool = { me in
                    rootAsked += 1
                    return heldMask == UIInterfaceOrientationMask.all.rawValue ? original(me, lockSelector) : true
                }
                class_replaceMethod(type, lockSelector, imp_implementationWithBlock(answer), method_getTypeEncoding(method))
            }
            // SwiftUI's root hands the lock question down to its own child screens
            // (childForInterfaceOrientationLock), and the last of them says "not locked". While the
            // reader holds the lock, the root keeps the question and answers it itself.
            let childSelector = #selector(getter: UIViewController.childForInterfaceOrientationLock)
            typealias ChildGetter = @convention(c) (AnyObject, Selector) -> UIViewController?
            if let method = class_getInstanceMethod(type, childSelector) {
                let original = unsafeBitCast(method_getImplementation(method), to: ChildGetter.self)
                let answer: @convention(block) (AnyObject) -> UIViewController? = { me in
                    heldMask == UIInterfaceOrientationMask.all.rawValue ? original(me, childSelector) : nil
                }
                class_replaceMethod(type, childSelector, imp_implementationWithBlock(answer), method_getTypeEncoding(method))
            }
        }
    }
    private static var scene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
    static func hold() {
        guard let scene else { return }
        if let root = scene.keyWindow?.rootViewController { answerFromRoot(root) }
        mask = switch scene.effectiveGeometry.interfaceOrientation {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        default: .all
        }
        refresh(scene)
    }
    static func release() {
        guard mask != .all else { return }
        mask = .all
        if let scene { refresh(scene) }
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
    /// Tells every screen to re-ask: the root and what it presents, and all their child screens
    /// (iOS may have remembered a child as the one to ask).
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
        if let root = scene.keyWindow?.rootViewController { visit(root, depth: 0) }
    }
}
