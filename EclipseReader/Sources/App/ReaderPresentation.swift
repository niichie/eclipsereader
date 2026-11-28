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

/// The full-screen screen the reader lives on; it answers iOS's orientation questions.
final class ReaderHostingController: UIHostingController<AnyView> {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { OrientationLock.mask }
    @available(iOS 26.0, *)
    override var prefersInterfaceOrientationLocked: Bool { OrientationLock.mask != .all }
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
                    shown.rootView = page(for: chapter)
                }
            } else if !coordinator.pending {
                present(chapter, from: anchor, coordinator: coordinator, attempt: 0)
            }
        } else if let shown = coordinator.presented {
            coordinator.presented = nil
            coordinator.shownID = nil
            OrientationLock.release()
            shown.presentingViewController?.dismiss(animated: true)
        }
    }

    private func page(for chapter: Chapter) -> AnyView {
        let binding = $chapter
        return AnyView(
            ReaderView(chapter: chapter)
                .environmentObject(model)
                .environment(\.closeReader) { binding.wrappedValue = nil }
                .preferredColorScheme(.dark)
                .tint(.white)
        )
    }

    /// Presents once the anchor is on screen, from the top-most screen already showing.
    private func present(_ chapter: Chapter, from anchor: UIViewController, coordinator: Coordinator, attempt: Int) {
        coordinator.pending = true
        DispatchQueue.main.async {
            guard self.chapter?.id == chapter.id else { coordinator.pending = false; return }
            // The anchor may be off screen (a series page pushed over the library takes the
            // library out of the window), so present from the app's window, not the anchor's.
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
            guard let window = anchor.view.window ?? scene?.keyWindow ?? scene?.windows.first, var top = window.rootViewController else {
                if attempt < 20 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        coordinator.pending = false
                        present(chapter, from: anchor, coordinator: coordinator, attempt: attempt + 1)
                    }
                } else { coordinator.pending = false }
                return
            }
            while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
            let host = ReaderHostingController(rootView: page(for: chapter))
            host.modalPresentationStyle = .fullScreen
            host.overrideUserInterfaceStyle = .dark
            host.view.backgroundColor = .black
            coordinator.presented = host
            coordinator.shownID = chapter.id
            top.present(host, animated: true) { coordinator.pending = false }
        }
    }
}
