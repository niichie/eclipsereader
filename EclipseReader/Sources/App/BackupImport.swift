import SwiftUI
import UniformTypeIdentifiers

/// Brings a Mihon, Tachiyomi or Tachimanga library over: each entry is added from the same site
/// when it's one of yours, otherwise found by title on your other sites. Read chapters, the page you
/// were on, categories and AniList / MyAnimeList links come along. Nothing is ever removed.
@MainActor
final class MihonImport: ObservableObject {
    struct Missed: Identifiable, Hashable {
        let id = UUID()
        let title: String
        let source: String?
    }
    @Published private(set) var running = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var current = ""
    @Published private(set) var summary: String?
    @Published private(set) var missed: [Missed] = []
    @Published var failure: String?
    private var task: Task<Void, Never>?

    func start(_ url: URL, model: LibraryModel) {
        guard !running else { return }
        failure = nil; summary = nil; missed = []
        let backup: MihonBackup
        do { backup = try Self.read(url) } catch { failure = error.localizedDescription; return }
        let entries = backup.manga.filter(\.favorite)
        guard !entries.isEmpty else { failure = "That backup has no series in its library."; return }
        running = true; done = 0; total = entries.count
        task = Task { await run(backup, entries: entries, model: model) }
    }

    func stop() { task?.cancel() }

    static func read(_ url: URL) throws -> MihonBackup {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else { throw MihonBackupError.notABackup }
        guard size <= 100 * 1024 * 1024 else { throw MihonBackupError.tooLarge }
        return try MihonBackup.parse(Data(contentsOf: url))
    }

    private func run(_ backup: MihonBackup, entries: [MihonBackup.Manga], model: LibraryModel) async {
        defer { running = false; current = "" }
        // Categories first, so entries can be filed as they arrive.
        var shelves: [Int64: String] = [:]
        for category in backup.categories.sorted(by: { $0.order < $1.order }) where !category.name.isEmpty {
            model.addCategory(category.name)
            if let made = model.categories.first(where: { $0.name.caseInsensitiveCompare(category.name) == .orderedSame }) {
                shelves[category.order] = made.id
            }
        }
        let sites = (model.state.sites ?? []).map { (name: $0.name, url: $0.url) }
        var added = 0, byTitle = 0, positions = 0
        for entry in entries {
            if Task.isCancelled { break }
            current = entry.title
            defer { done += 1 }
            let sourceName = backup.sources[entry.source]
            var series: MangaSeries?
            if let address = MihonBackup.address(of: entry, sourceName: sourceName, sites: sites),
               case .series(let found, _)? = try? await model.addLink(address.absoluteString, title: entry.title) {
                series = found
            } else if !entry.title.isEmpty, let (url, found) = await model.readableElsewhere(entry.title, avoiding: nil),
                      case .series(let other, _) = model.commit(url, found) {
                series = other; byTitle += 1
            }
            guard let series else { missed.append(Missed(title: entry.title, source: sourceName)); continue }
            added += 1
            positions += apply(entry, to: series, shelves: shelves, model: model)
        }
        model.save()
        var parts = ["Added \(added) of \(entries.count) series"]
        if byTitle > 0 { parts.append("\(byTitle) found by title on another site") }
        parts.append("\(positions) chapter\(positions == 1 ? "" : "s") marked as you left them")
        summary = parts.joined(separator: ", ") + "." + (Task.isCancelled ? " Stopped early." : "")
    }

    /// Read chapters, the page you were on, categories and tracker links. Returns how many chapters changed.
    private func apply(_ entry: MihonBackup.Manga, to series: MangaSeries, shelves: [Int64: String], model: LibraryModel) -> Int {
        var changed = 0
        for chapter in entry.chapters where chapter.read || chapter.lastPageRead > 0 {
            guard let ours = MihonBackup.matchChapter(chapter, in: series.chapters) else { continue }
            let when = entry.history[chapter.url] ?? Date(timeIntervalSince1970: 1)
            let existing = model.state.progress[ours.id]
            // Never undo reading done here: only fill in what this library doesn't know yet.
            if existing?.completed == true { continue }
            if chapter.read {
                model.state.progress[ours.id] = ChapterProgress(page: 0, pageCount: 1, completed: true, updated: when)
            } else if existing == nil {
                model.state.progress[ours.id] = ChapterProgress(page: chapter.lastPageRead, pageCount: chapter.lastPageRead + 2, updated: when)
            } else { continue }
            changed += 1
        }
        for order in entry.categories {
            guard let id = shelves[order], let shelf = model.categories.first(where: { $0.id == id }) else { continue }
            if !model.isIn(shelf, series) { model.set([series], in: shelf, true) }
        }
        for track in entry.tracking where track.mediaID > 0 && track.mediaID <= Int64(Int32.max) {
            switch track.syncID {
            case MihonBackup.aniListID where model.state.aniListLinks?[series.id] == nil:
                var links = model.state.aniListLinks ?? [:]; links[series.id] = Int(track.mediaID); model.state.aniListLinks = links
            case MihonBackup.myAnimeListID where model.state.malLinks?[series.id] == nil:
                var links = model.state.malLinks ?? [:]; links[series.id] = Int(track.mediaID); model.state.malLinks = links
            default: break
            }
        }
        return changed
    }
}

/// Settings › Backup & restore › Import from Mihon, Tachiyomi or Tachimanga.
struct MihonImportSheet: View {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var importer = MihonImport()
    @State private var choosing = false
    @State private var searching: MihonImport.Missed?
    static let types: [UTType] = [UTType(filenameExtension: "tachibk"), .gzip, .data]
        .compactMap { $0 }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    if importer.running {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: Double(importer.done), total: Double(max(importer.total, 1)))
                            Text("\(importer.done) of \(importer.total): \(importer.current)").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Button("Stop", role: .destructive) { importer.stop() }
                    } else {
                        Button { choosing = true } label: { Label("Choose a backup file…", systemImage: "doc.badge.plus") }
                    }
                    if let summary = importer.summary { Text(summary).font(.subheadline) }
                    if let failure = importer.failure { Text(failure).font(.subheadline).foregroundStyle(.orange) }
                } footer: {
                    Text("In Mihon or Tachiyomi: More › Backup and restore › Create backup. In Tachimanga: create a Tachiyomi-compatible backup. Then pick the .tachibk file here. Each series is added from the same site when it's one of yours, or found by title on your others; read chapters, categories and AniList or MyAnimeList links come along. Nothing in your library is removed or overwritten.")
                }
                if !importer.missed.isEmpty {
                    Section {
                        ForEach(importer.missed) { item in
                            Button { searching = item } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).foregroundStyle(.primary)
                                    if let source = item.source { Text("Was on \(source)").font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    } header: { Text("Not found on your sites") } footer: {
                        Text("Tap one to search every site for it, or add its site in Browse › Add or manage sources and import again.")
                    }
                }
            }
            .scrollContentBackground(.hidden).background(EclipseBackground())
            .navigationTitle("Import a library").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .interactiveDismissDisabled(importer.running)
            .fileImporter(isPresented: $choosing, allowedContentTypes: Self.types) { result in
                switch result {
                case .success(let url): importer.start(url, model: model)
                case .failure(let error): importer.failure = error.localizedDescription
                }
            }
            .sheet(item: $searching) { item in GlobalSearchSheet(query: item.title).environmentObject(model) }
        }
    }
}
