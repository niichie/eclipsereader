import SwiftUI

/// How a reader closes itself when it was shown by `readerCover` (UIKit presentation).
private struct CloseReaderKey: EnvironmentKey { static let defaultValue: (@MainActor () -> Void)? = nil }
extension EnvironmentValues {
    var closeReader: (@MainActor () -> Void)? {
        get { self[CloseReaderKey.self] }
        set { self[CloseReaderKey.self] = newValue }
    }
}

extension View {
    /// Shows the reader full screen, like `fullScreenCover`, but in our own hosting controller,
    /// which is the screen iOS asks about orientation. That's what lets the reader's rotation lock
    /// work: on iOS 27 an app's supported orientations are only a hint, and a lock has to be
    /// requested by the screen that's showing (`prefersInterfaceOrientationLocked`).
    func readerCover(item: Binding<Chapter?>) -> some View { modifier(ReaderCover(chapter: item)) }
}

private struct ReaderCover: ViewModifier {
    @Binding var chapter: Chapter?
    @EnvironmentObject private var model: LibraryModel
    func body(content: Content) -> some View {
        content.background(ReaderPresenter(chapter: $chapter, model: model).frame(width: 0, height: 0).allowsHitTesting(false))
    }
}

/// The reader's screen. It is the root of its own window (see ReaderWindows), because iOS asks a
/// window's root screen whether to lock rotation; on the Duo's inner display a presented screen's
/// answer is ignored, and SwiftUI's own root hands the question to screens that say "not locked".
final class ReaderHostingController: UIHostingController<AnyView> {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { OrientationLock.mask }
    @available(iOS 26.0, *)
    override var prefersInterfaceOrientationLocked: Bool { OrientationLock.mask != .all }
    /// Answer the lock question here rather than passing it to SwiftUI's inner screens.
    @available(iOS 26.0, *)
    override var childForInterfaceOrientationLock: UIViewController? { nil }
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { _ in OrientationLock.screenMayHaveChanged() }
    }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        OrientationLock.screenMayHaveChanged()
    }
}

/// A reader's window. A tap that lands on the window itself rather than on the reader (only
/// possible if the reader isn't covering it) goes through to the app instead of being swallowed.
final class ReaderWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// Shows readers in a window of their own above the app, sliding up like a full-screen cover.
@MainActor
enum ReaderWindows {
    private static var open: [UIWindow] = []
    static var isShowing: Bool { !open.isEmpty }

    static func show(_ host: ReaderHostingController, in scene: UIWindowScene, completion: @escaping () -> Void = {}) {
        let window = ReaderWindow(windowScene: scene)
        window.windowLevel = .normal + 1 + CGFloat(open.count)
        window.overrideUserInterfaceStyle = .dark
        window.backgroundColor = .clear
        window.rootViewController = host
        open.append(window)
        window.frame = scene.coordinateSpace.bounds
        window.makeKeyAndVisible()
        // Lay the reader out at full size first. A transform set before the window sizes its
        // root view leaves the reader off screen, with its empty window covering the app and
        // taking every tap (build 182).
        window.layoutIfNeeded()
        host.view.frame = window.bounds
        host.view.transform = CGAffineTransform(translationX: 0, y: window.bounds.height)
        UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            host.view.transform = .identity
        } completion: { _ in
            host.view.transform = .identity
            if host.view.frame != window.bounds { host.view.frame = window.bounds }
            completion()
        }
    }

    /// Closes the window holding this reader (if it's still open).
    static func close(_ host: UIViewController?) {
        guard let host, let index = open.firstIndex(where: { $0.rootViewController === host }) else { return }
        let window = open.remove(at: index)
        OrientationLock.release()
        host.presentedViewController?.dismiss(animated: false)
        let height = window.bounds.height
        UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseIn]) {
            host.view.transform = CGAffineTransform(translationX: 0, y: height)
        } completion: { _ in
            window.isHidden = true
            window.rootViewController = nil
            // Hand the keyboard and focus back to the window underneath.
            (open.last ?? window.windowScene?.windows.first { $0.windowLevel == .normal && !$0.isHidden })?.makeKey()
        }
    }
}

private struct ReaderPresenter: UIViewControllerRepresentable {
    @Binding var chapter: Chapter?
    let model: LibraryModel

    @MainActor final class Coordinator {
        weak var presented: ReaderHostingController?
        var shownID: String?
        var pending = false
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> UIViewController {
        let anchor = UIViewController()
        anchor.view.isUserInteractionEnabled = false
        return anchor
    }
    func updateUIViewController(_ anchor: UIViewController, context: Context) {
        let coordinator = context.coordinator
        if let chapter {
            if let shown = coordinator.presented {
                if coordinator.shownID != chapter.id {
                    coordinator.shownID = chapter.id
                    shown.rootView = page(for: chapter, host: shown)
                }
            } else if !coordinator.pending {
                present(chapter, from: anchor, coordinator: coordinator, attempt: 0)
            }
        } else if let shown = coordinator.presented {
            coordinator.presented = nil
            coordinator.shownID = nil
            ReaderWindows.close(shown)
        }
    }

    private func page(for chapter: Chapter, host: ReaderHostingController) -> AnyView {
        let binding = $chapter
        return AnyView(
            ReaderView(chapter: chapter)
                .environmentObject(model)
                // Close the window directly too, so a reader always closes even if the screen
                // that opened it has gone away meanwhile.
                .environment(\.closeReader) { [weak host] in binding.wrappedValue = nil; ReaderWindows.close(host) }
                .preferredColorScheme(.dark)
                .tint(.white)
        )
    }

    /// Opens once the app's window is ready.
    private func present(_ chapter: Chapter, from anchor: UIViewController, coordinator: Coordinator, attempt: Int) {
        coordinator.pending = true
        DispatchQueue.main.async {
            guard self.chapter?.id == chapter.id else { coordinator.pending = false; return }
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = anchor.view.window?.windowScene ?? scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
                if attempt < 20 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        coordinator.pending = false
                        present(chapter, from: anchor, coordinator: coordinator, attempt: attempt + 1)
                    }
                } else { coordinator.pending = false }
                return
            }
            let host = ReaderHostingController(rootView: AnyView(Color.black))
            host.rootView = page(for: chapter, host: host)
            host.overrideUserInterfaceStyle = .dark
            host.view.backgroundColor = .black
            coordinator.presented = host
            coordinator.shownID = chapter.id
            ReaderWindows.show(host, in: scene) { coordinator.pending = false }
        }
    }
}
