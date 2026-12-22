import SwiftUI

/// One row of covers on the library's home: new chapters, or one of your categories.
struct LibraryShelf: View {
    let model: LibraryModel
    let id: String
    let title: String
    let series: [MangaSeries]
    let width: CGFloat
    let zoom: Namespace.ID
    @Binding var reader: Chapter?
    let open: (MangaSeries) -> Void
    let showAll: () -> Void
    let startSelecting: (String) -> Void
    @State private var coverFor: MangaSeries?
    /// Longer shelves carry on behind the title's arrow.
    private static let most = 20
    /// The same series can be on a shelf and in the grid below, so each has its own zoom source.
    static func zoomID(shelf: String, series: String) -> String { "\(shelf)|\(series)" }
    var body: some View {
        let cardWidth = Eclipse.cardWidth(available: width)
        VStack(alignment: .leading, spacing: 10) {
            Button(action: showAll) {
                HStack(spacing: 8) {
                    Text(title).font(.title3.weight(.bold)).lineLimit(1)
                    Text("\(series.count)").font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(series.count) series. Show all")
            FadingRow {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(series.prefix(Self.most))) { item in
                        Button { open(item) } label: {
                            SeriesCard(series: item, width: cardWidth)
                                .frame(width: cardWidth)
                                .zoomSource(Self.zoomID(shelf: id, series: item.id), in: zoom)
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityIdentifier("shelf-\(item.title)")
                        .contextMenu {
                            SeriesMenu(model: model, item: item, read: { reader = $0 }, changeCover: { coverFor = item },
                                       select: { startSelecting(item.id) })
                        }
                    }
                }
                .padding(.trailing, 24)
            }
        }
        .sheet(item: $coverFor) { series in CoverPicker(series: series).environmentObject(model) }
    }
}

/// The long-press menu of a cover in the library.
struct SeriesMenu: View {
    @ObservedObject var model: LibraryModel
    let item: MangaSeries
    let read: (Chapter) -> Void
    let changeCover: () -> Void
    let select: (() -> Void)?
    var body: some View {
        if let chapter = model.resume(item) {
            Button { read(chapter) } label: { Label("Continue \(ChapterText.split(chapter.title).name)", systemImage: "book") }
        }
        Button { model.toggleFavorite(item) } label: {
            Label(model.isFavorite(item) ? "Remove from favourites" : "Add to favourites", systemImage: model.isFavorite(item) ? "star.slash" : "star")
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
        Button(role: .destructive) { model.remove(item) } label: { Label("Remove from library", systemImage: "trash") }
    }
}

/// How far the series page has scrolled. Kept out of the page's own state, so only the artwork
/// behind it redraws while you scroll, not the whole chapter list.
@MainActor final class SeriesScroll: ObservableObject {
    /// Where the header's top edge is: 0 at rest, negative once scrolled up, positive when pulled down.
    @Published private(set) var top: CGFloat = 0
    private var last: CGFloat = 0
    func moved(to y: CGFloat) { last = y; top = y }
    /// The header left the screen (its position is no longer reported), or came back.
    func hidden() { top = -4000 }
    func shown() { top = last }
}

/// The series page's backdrop: the cover across the top of the screen, fading into the chapters,
/// with the whole page washed in the cover's colour.
struct SeriesBackdrop: View {
    let cover: URL?
    let referer: Chapter?
    let tint: Color
    /// Wide screens show the cover blurred, behind a sharp copy beside the title.
    let wide: Bool
    let height: CGFloat
    @ObservedObject var scroll: SeriesScroll
    var body: some View {
        let pulled = max(0, scroll.top), moved = min(0, scroll.top)
        ZStack(alignment: .top) {
            Color.black
            LinearGradient(colors: [tint.opacity(0.36), tint.opacity(0.15), tint.opacity(0.07)], startPoint: .top, endPoint: .bottom)
            if let cover {
                CoverView(url: cover, referer: referer, maxPixels: 1600, backdrop: true)
                    .frame(height: height + pulled)
                    .blur(radius: wide ? 34 : 0)
                    // Darker behind the status bar and behind the title, so both stay readable on pale covers.
                    .overlay {
                        LinearGradient(stops: [.init(color: .black.opacity(0.45), location: 0), .init(color: .black.opacity(0), location: 0.24),
                                               .init(color: .black.opacity(0.1), location: 0.38), .init(color: .black.opacity(0.72), location: 0.75),
                                               .init(color: .black.opacity(0.6), location: 1)], startPoint: .top, endPoint: .bottom)
                    }
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .opacity(Double(max(0, 1 + moved / (height * 0.85))) * (wide ? 0.6 : 1))
                    .offset(y: moved)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
