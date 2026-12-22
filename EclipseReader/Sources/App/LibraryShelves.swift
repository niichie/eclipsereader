import SwiftUI
import CoreImage

/// The long-press menu of a cover in the library.
struct SeriesMenu: View {
    @ObservedObject var model: LibraryModel
    let item: MangaSeries
    let read: (Chapter) -> Void
    let changeCover: () -> Void
    let select: (() -> Void)?
    let remove: () -> Void
    var body: some View {
        if let chapter = model.resume(item) {
            Button { read(chapter) } label: { Label("Continue \(ChapterText.split(chapter.title).name)", systemImage: "book") }
        }
        Button { model.toggleFavorite(item) } label: {
            Label(model.isFavorite(item) ? "Remove from favourites" : "Add to favourites", systemImage: model.isFavorite(item) ? "star.slash" : "star")
        }
        if !model.progress(of: item).finished && !item.chapters.isEmpty {
            Button { model.markAllRead([item]) } label: { Label("Mark all as read", systemImage: "checkmark.circle") }
        }
        Button(action: changeCover) { Label("Change cover…", systemImage: "photo") }
        if let select {
            Button(action: select) { Label("Select", systemImage: "checkmark.circle") }
        }
        Picker("Reads as", selection: Binding(get: { model.styleOverride(item.id) }, set: { model.setStyle($0, for: item.id) })) {
            ForEach(ReadingStyle.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
        }
        if !model.categories.isEmpty {
            Menu {
                ForEach(model.categories) { category in
                    let member = model.isIn(category, item)
                    Button { model.set([item], in: category, !member) } label: {
                        Label(category.name, systemImage: member ? "checkmark" : "folder")
                    }
                }
            } label: { Label("Categories", systemImage: "folder") }
        }
        Button { model.setHidden(!model.isHidden(item), item) } label: {
            Label(model.isHidden(item) ? "Unhide" : "Hide", systemImage: model.isHidden(item) ? "eye" : "eye.slash")
        }
        Button(role: .destructive, action: remove) { Label("Remove from library…", systemImage: "trash") }
    }
}

/// The series page's backdrop: a soft wash of the cover and its colour behind the header. It stays
/// put while the page scrolls, so scrolling never redraws it.
struct SeriesBackdrop: View {
    let cover: URL?
    let referer: Chapter?
    let tint: Color
    var body: some View {
        ZStack(alignment: .top) {
            Color.black
            if let cover {
                CoverView(url: cover, referer: referer, backdrop: true)
                    .frame(height: 440)
                    .opacity(0.5)
                    .overlay {
                        LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.45), .black], startPoint: .top, endPoint: .bottom)
                    }
            }
            LinearGradient(colors: [tint.opacity(0.2), tint.opacity(0.08)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Blurs a small copy of a cover once, instead of the screen blurring it on every frame.
enum CoverBlur {
    /// CIContext is safe to share between threads.
    nonisolated(unsafe) private static let context = CIContext()
    static func apply(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        let soft = input.clampedToExtent().applyingGaussianBlur(sigma: Double(max(image.width, image.height)) / 14)
        return context.createCGImage(soft, from: input.extent)
    }
}
