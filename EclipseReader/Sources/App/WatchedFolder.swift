import SwiftUI

/// The folder eclipsereader watches for your own manga (Files, iCloud Drive, a USB drive or SSD).
enum WatchedFolder {
    private static let bookmarkKey = "watchedFolder"
    static var name: String? { resolve()?.lastPathComponent }
    static func set(_ url: URL?) {
        guard let url else { UserDefaults.standard.removeObject(forKey: bookmarkKey); return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: bookmarkKey)
        }
    }
    static func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        if stale, let url { set(url) }
        return url
    }
}

extension LibraryModel {
    /// Reads new chapters from the watched folder: new series folders become series, and new items in
    /// a series folder are added to that series as new chapters. Returns how many chapters were added.
    @discardableResult
    func scanWatchedFolder() async -> Int {
        guard let root = WatchedFolder.resolve() else { return 0 }
        var folders = state.watchedSeries ?? [:]
        var items = state.watchedItems ?? [:]
        var known: [String: Set<String>] = [:]
        for (folder, id) in folders where series(id: id) != nil { known[folder] = Set(items[id] ?? []) }
        let ignored = Set(state.watchedIgnored ?? [])
        guard let found = try? await LocalBooks.shared.scan(root: root, known: known, ignored: ignored), !found.isEmpty else { return 0 }
        var added = 0
        for scanned in found {
            if let id = folders[scanned.folder], var list = state.series, let index = list.firstIndex(where: { $0.id == id }) {
                var series = list[index]
                let have = Set(series.chapters.map(\.id))
                let fresh = scanned.chapters.filter { !have.contains($0.id) }
                series.chapters = Self.ordered(series.chapters + fresh)
                list[index] = series
                state.series = list
                markNew(fresh, in: id)
                added += fresh.count
                items[id] = (items[id] ?? []) + scanned.items
            } else {
                let token = UUID().uuidString.lowercased()
                let chapters = Self.ordered(scanned.chapters)
                let cover = try? await LocalBooks.shared.pages(chapters[0]).first?.url
                var series = MangaSeries(id: "local-" + token, url: URL(string: "eclipselib://series/\(token)")!,
                                         title: scanned.folder, cover: cover, kind: .local, chapters: chapters)
                series.inLibrary = true
                state.series = [series] + allSeries
                folders[scanned.folder] = series.id
                items[series.id] = scanned.items
                added += chapters.count
            }
        }
        state.watchedSeries = folders
        state.watchedItems = items
        save()
        return added
    }

    /// Chapters in natural name order ("2" before "10"), numbered 1, 2, 3…
    static func ordered(_ chapters: [Chapter]) -> [Chapter] {
        chapters.sorted { ChapterOrder.natural($0.title, $1.title) }
            .enumerated().map { Chapter(url: $1.url, title: $1.title, number: String($0 + 1)) }
    }
}

/// The watched-folder controls in Add manga.
struct WatchedFolderSection: View {
    @EnvironmentObject private var model: LibraryModel
    @State private var choosing = false
    @State private var name = WatchedFolder.name
    @State private var working = false
    @State private var message: String?
    var body: some View {
        Section {
            if let name {
                LabeledContent("Watching", value: name)
                Button {
                    working = true; message = nil
                    Task {
                        let count = await model.scanWatchedFolder()
                        working = false
                        message = count == 0 ? "Nothing new in “\(name)”." : "Added \(count) chapter\(count == 1 ? "" : "s")."
                    }
                } label: {
                    HStack { Label("Check the folder now", systemImage: "arrow.clockwise"); Spacer(); if working { ProgressView() } }
                }.disabled(working)
                Button("Stop watching", role: .destructive) { WatchedFolder.set(nil); self.name = nil; message = nil }
            } else {
                Button { choosing = true } label: { Label("Watch a folder…", systemImage: "folder.badge.gearshape") }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Your own collection") } footer: {
            Text("Each folder inside the one you pick is a series; its CBZ, ZIP, CBR or PDF files, or folders of images, are the chapters. Drop new chapters in and they're added when you open the app or pull down to check for updates. Files are read where they are and never changed.")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            WatchedFolder.set(url)
            name = WatchedFolder.name
            working = true; message = nil
            Task {
                let count = await model.scanWatchedFolder()
                working = false
                message = count == 0 ? "No series folders with chapters were found yet." : "Added \(count) chapter\(count == 1 ? "" : "s")."
            }
        }
    }
}
