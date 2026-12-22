import SwiftUI

/// Runs one query against every source at once; each source fills in as it answers.
@MainActor
final class GlobalSearchModel: ObservableObject {
    /// The search page's last search. If the page is closed and shown again by the system (not by
    /// Done), it picks this up, results and all, instead of starting over.
    private static var resumableSearch: (key: String, model: GlobalSearchModel, started: Date)?
    static func resumable(for key: String) -> GlobalSearchModel {
        if let last = resumableSearch, last.key == key, Date().timeIntervalSince(last.started) < 600 { return last.model }
        let model = GlobalSearchModel()
        resumableSearch = (key, model, Date())
        return model
    }
    static func forgetResumable() { resumableSearch = nil }
    enum Phase: Equatable { case loading, done([DiscoverItem]), failed }
    struct Section: Identifiable {
        let source: SearchSource
        var phase: Phase
        var id: String { source.id }
    }
    @Published private(set) var sections: [Section] = []
    /// Sites with results, in the order their results arrived (shown in that order, so rows never jump).
    @Published private(set) var arrived: [String] = []
    /// Kept between launches: how each site has done in your searches.
    @Published private(set) var reliability: SearchReliability = GlobalSearchModel.storedReliability()
    nonisolated static let reliabilityKey = "globalSearchReliability"
    nonisolated private static func storedReliability() -> SearchReliability {
        UserDefaults.standard.data(forKey: reliabilityKey).flatMap { try? JSONDecoder().decode(SearchReliability.self, from: $0) } ?? SearchReliability()
    }
    /// Sites that haven't answered your last five searches (offered to switch off when a search ends).
    var failingSites: [SearchSource] {
        let ids = Set(reliability.failing(sections.map(\.id)))
        return sections.map(\.source).filter { ids.contains($0.id) }
    }
    /// Switches off several sites at once (from the "haven't answered" suggestion).
    func turnOff(_ sources: [SearchSource]) {
        for source in sources { setIncluded(source, false) }
    }
    @Published private(set) var query = ""
    /// Every site this search could use; the ones switched off in the Sites menu are not queried.
    @Published private(set) var candidates: [SearchSource] = []
    @Published private(set) var excluded: Set<String> = GlobalSearchModel.storedExclusions()
    private var queries: [String: String] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    nonisolated static let exclusionsKey = "globalSearchExcludedSources"
    nonisolated private static func storedExclusions() -> Set<String> {
        Set((UserDefaults.standard.string(forKey: exclusionsKey) ?? "").split(separator: "\n").map(String.init))
    }

    /// Use the installed catalog for membership; native adapters only choose how a site is searched.
    static func sources(saved: [SavedSite], novels: Bool = false) -> [SearchSource] {
        var seen = Set<String>()
        return saved.compactMap { site in
            guard site.hidden != true, (site.category == .novels) == novels,
                  site.category.map(Interests.categories.contains) ?? true else { return nil }
            let kind: SearchSource.Kind = switch site.url.host?.lowercased().replacingOccurrences(of: "www.", with: "") {
            case "mangadex.org": .mangaDex
            case "weebcentral.com": .weebCentral
            case "webtoons.com": .webtoons
            case "ncode.syosetu.com", "syosetu.com": .syosetu
            case "kakuyomu.jp": .kakuyomu
            default: .site(site.url)
            }
            let source = SearchSource(name: site.name, kind: kind, novels: novels)
            return seen.insert(source.id).inserted ? source : nil
        }
    }

    /// `queries`: a different search text for some sources (by id), like a Japanese title for Syosetu.
    /// `only`: search just that one site (a site you picked by name is searched even if it's switched off).
    func run(_ text: String, sources: [SearchSource], queries: [String: String] = [:], only: String? = nil) {
        cancel()
        query = text
        candidates = sources
        self.queries = queries
        // Dependable sites start first: browser-read sites are searched a few at a time, so the
        // start order decides how soon results appear.
        let wanted = only.map { id in sources.filter { $0.id == id } } ?? sources.filter { !excluded.contains($0.id) }
        let order = reliability.ordered(wanted.map(\.id))
        let active = order.compactMap { id in wanted.first { $0.id == id } }
        arrived = []
        sections = active.map { Section(source: $0, phase: .loading) }
        for source in active { start(source) }
    }
    /// Switches one site in or out of every search. Turning a site on searches it now; the others keep their results.
    func setIncluded(_ source: SearchSource, _ on: Bool) {
        if on { excluded.remove(source.id) } else { excluded.insert(source.id) }
        UserDefaults.standard.set(excluded.sorted().joined(separator: "\n"), forKey: Self.exclusionsKey)
        if on {
            guard !query.isEmpty, !sections.contains(where: { $0.id == source.id }) else { return }
            let order = candidates.map(\.id)
            sections.append(Section(source: source, phase: .loading))
            sections.sort { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
            start(source)
        } else {
            tasks[source.id]?.cancel(); tasks[source.id] = nil
            sections.removeAll { $0.id == source.id }
            arrived.removeAll { $0 == source.id }
        }
    }
    func setAll(_ on: Bool) {
        excluded = on ? [] : Set(candidates.map(\.id))
        UserDefaults.standard.set(excluded.sorted().joined(separator: "\n"), forKey: Self.exclusionsKey)
        if !query.isEmpty { run(query, sources: candidates, queries: queries) }
    }
    private func start(_ source: SearchSource) {
        let text = query
        let wanted = queries[source.id] ?? text
        tasks[source.id] = Task { [weak self] in
            // A site gets 20 seconds; after that it counts as not answering (and goes in the
            // "Try in browser" menu), so one slow site can't keep the search running for minutes.
            let phase: Phase = await withTaskGroup(of: Phase?.self) { group in
                group.addTask {
                    do {
                        return .done(try await GlobalSearch.search(source, query: wanted))
                    } catch {
                        // Sites that only answer browsers: read their search page the way Safari would.
                        guard case .site = source.kind else { return .failed }
                        let found = await Self.rendered(source, query: wanted)
                        return found.isEmpty ? .failed : .done(found)
                    }
                }
                group.addTask { try? await Task.sleep(for: .seconds(20)); return nil }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first ?? .failed
            }
            guard let self, !Task.isCancelled, self.query == text,
                  let i = self.sections.firstIndex(where: { $0.id == source.id }) else { return }
            self.sections[i].phase = phase
            let outcome: SearchReliability.Outcome = switch phase {
            case .done(let items): items.isEmpty ? .empty : .results
            default: .noAnswer
            }
            self.reliability.record(source.id, outcome)
            if let data = try? JSONEncoder().encode(self.reliability) {
                UserDefaults.standard.set(data, forKey: Self.reliabilityKey)
            }
            if case .done(let items) = phase, !items.isEmpty, !self.arrived.contains(source.id) {
                withAnimation(.easeOut(duration: 0.25)) { self.arrived.append(source.id) }
            }
        }
    }
    private static func rendered(_ source: SearchSource, query: String) async -> [DiscoverItem] {
        guard case .site(let root) = source.kind, let url = GlobalSearch.searchURLs(root: root, query: query).last,
              let html = try? await PageRenderer.searchHTML(for: url) else { return [] }
        return GlobalSearch.relevant(GlobalSearch.results(in: html, base: url), to: query)
    }
    func cancel() {
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
    }
    var finished: Bool { !sections.contains { $0.phase == .loading } }
}

/// Mihon-style global search: one row of covers per source, empty sources folded into a footnote.
struct GlobalSearchResults: View {
    @EnvironmentObject private var library: LibraryModel
    @ObservedObject var search: GlobalSearchModel
    /// Shows a busy overlay on the item being added or opened.
    var busyID: String?
    @State private var browser: BrowseTarget?
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var cardWidth: CGFloat { Eclipse.cardWidth(regular: sizeClass == .regular) }
    var showLibrary = true
    let pick: (DiscoverItem) -> Void
    var body: some View {
        let mine = showLibrary ? library.librarySeries.filter { !search.query.isEmpty && $0.title.localizedCaseInsensitiveContains(search.query) } : []
        VStack(alignment: .leading, spacing: 20) {
            if !mine.isEmpty {
                row(title: "In your library", host: nil, count: mine.count) {
                    ForEach(mine) { series in
                        card(title: series.title, cover: library.cover(for: series), detail: library.style(for: series.id).title,
                             owned: true, busy: false, referer: series.chapters.first) {
                            pick(DiscoverItem(id: series.id, title: series.title, url: series.url, cover: nil, detail: nil))
                        }
                    }
                }
            }
            // Only sites that found something, in the order they answered; the rest keep searching in
            // the background behind one progress line instead of a row of placeholders each.
            if !search.finished && !search.sections.isEmpty {
                SearchProgressLine(total: search.sections.count,
                                   done: search.sections.filter { $0.phase != .loading }.count,
                                   found: search.arrived.count)
            }
            // Each series once, with the sites it's on, instead of the same cover in every site's row.
            // Exact title matches first, then series on more sites; new ones slide in as sites answer.
            let works = GlobalSearch.group(search.arrived.compactMap { id -> (site: String, items: [DiscoverItem])? in
                guard let section = search.sections.first(where: { $0.id == id }),
                      case .done(let items) = section.phase, !items.isEmpty else { return nil }
                return (section.source.name, items)
            }, query: search.query)
            if !works.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Results").font(.title3.weight(.bold))
                        Text("\(works.count)").font(.caption.weight(.bold)).monospacedDigit()
                            .padding(.horizontal, 7).padding(.vertical, 2).background(Eclipse.accent.opacity(0.35), in: Capsule())
                        Spacer()
                        Text("Hold a cover to pick the site").font(.caption).foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth, maximum: cardWidth + 20), spacing: 12, alignment: .top)],
                              alignment: .leading, spacing: 18) {
                        ForEach(works) { work in
                            let first = work.entries[0].item
                            card(title: work.title, cover: work.cover ?? cover(for: first),
                                 detail: work.sites.count == 1 ? work.sites[0] : "\(work.sites[0]) +\(work.sites.count - 1)",
                                 owned: library.ownsWork(title: work.title, url: first.url),
                                 busy: work.entries.contains { busyID == $0.item.id }, referer: nil) {
                                pick(first)
                            }
                            .contextMenu {
                                Section("Open from") {
                                    ForEach(work.entries, id: \.item.id) { entry in
                                        Button(entry.site, systemImage: "arrow.up.right.square") { pick(entry.item) }
                                    }
                                }
                            }
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        }
                    }
                }
                .animation(.easeOut(duration: 0.25), value: works.map(\.id))
            }
            let empty = search.sections.filter { if case .done(let items) = $0.phase { return items.isEmpty } else { return false } }
            let failed = search.sections.filter { $0.phase == .failed }
            // One compact line for sites that didn't answer, with their browser searches in a menu,
            // instead of a separate button per site.
            if !failed.isEmpty && search.finished {
                let browsable = failed.compactMap { section -> (String, URL)? in
                    guard case .site(let root) = section.source.kind else { return nil }
                    return (section.source.name, GlobalSearch.searchURLs(root: root, query: search.query).first ?? root)
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(failed.count) site\(failed.count == 1 ? "" : "s") didn’t answer")
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    if !browsable.isEmpty {
                        Menu {
                            ForEach(browsable.indices, id: \.self) { i in
                                Button(browsable[i].0, systemImage: "safari") { browser = BrowseTarget(url: browsable[i].1) }
                            }
                        } label: {
                            Label("Try in browser", systemImage: "chevron.down").labelStyle(TrailingIconLabel())
                                .font(.footnote.weight(.semibold))
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 11).eclipseCard(cornerRadius: 12)
            }
            // Sites that haven't answered your last five searches: offer to switch them off.
            let failing = search.finished ? search.failingSites : []
            if !failing.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(failing.count == 1
                         ? "\(failing[0].name) hasn’t answered your last 5 searches."
                         : "\(failing.count) sites haven’t answered your last 5 searches: " + failing.map(\.name).joined(separator: ", ") + ".")
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button(failing.count == 1 ? "Turn off" : "Turn them off") { search.turnOff(failing) }
                        .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 14).padding(.vertical, 11).eclipseCard(cornerRadius: 12)
            }
            let anything = !mine.isEmpty || search.sections.contains { section in
                if case .done(let items) = section.phase { return !items.isEmpty } else { return false }
            }
            if search.finished && !search.query.isEmpty && !anything {
                // Nothing anywhere: say what was searched and how to widen it, instead of a blank page.
                VStack(alignment: .leading, spacing: 8) {
                    Label("No results for “\(search.query)”", systemImage: "magnifyingglass").font(.headline)
                    Text(search.sections.isEmpty
                         ? "Every site is switched off for search. Turn some back on in the sites menu."
                         : "Searched \(search.sections.count) site\(search.sections.count == 1 ? "" : "s"). Try a shorter title or the original-language name, or switch more sites on in the sites menu.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(16).eclipseCard(cornerRadius: 14)
            } else if !empty.isEmpty && search.finished {
                Text("\(empty.count) other site\(empty.count == 1 ? "" : "s") had no matches.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .fullScreenCover(item: $browser) { target in MangaBrowserView(start: target.url).environmentObject(library) }
    }
    /// A result's own cover, or the one already known for that series (the built-in Berserk, things in your library).
    private func cover(for item: DiscoverItem) -> URL? {
        if let cover = item.cover { return cover }
        guard let known = library.series(id: item.id) ?? library.allSeries.first(where: { $0.url == item.url }) else { return nil }
        return library.cover(for: known)
    }
    private func row<Content: View>(title: String, host: String?, count: Int?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title).font(.headline)
                if let count {
                    Text("\(count)").font(.caption2.weight(.bold)).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Eclipse.accent.opacity(0.5), in: Capsule())
                } else {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                if let host { Text(host).font(.caption).foregroundStyle(.secondary) }
            }
            FadingRow {
                LazyHStack(alignment: .top, spacing: 12) { content() }.padding(.vertical, 2)
            }
        }
    }
    private func card(title: String, cover: URL?, detail: String?, owned: Bool, busy: Bool, referer: Chapter?,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                CoverView(url: cover, referer: referer, title: title)
                    .frame(width: cardWidth, height: cardWidth / 0.7)
                    .clipShape(RoundedRectangle(cornerRadius: Eclipse.cardRadius))
                    .overlay {
                        if busy {
                            ZStack { Color.black.opacity(0.5); ProgressView().tint(.white) }
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if owned {
                            Image(systemName: "checkmark.circle.fill").font(.callout).foregroundStyle(Eclipse.highlight)
                                .background(Circle().fill(.black)).padding(5)
                        }
                    }
                    .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                Text(title).font(.caption.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(width: cardWidth, alignment: .leading)
        }
        .buttonStyle(PressableStyle())
        .disabled(busy)
    }
}

/// Move a series when its site dies or changes address. Reading progress follows by chapter number.
struct MigrateSheet: View {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let series: MangaSeries
    @StateObject private var search = GlobalSearchModel()
    @State private var query: String
    @State private var link = ""
    @State private var address = ""
    @State private var busyID: String?
    @State private var candidate: Candidate?
    @State private var message: String?
    struct Candidate: Identifiable {
        let url: URL
        let found: LinkInspection
        var id: String { url.absoluteString }
    }
    init(series: MangaSeries) {
        self.series = series
        _query = State(initialValue: series.title)
    }
    var body: some View {
        let tracked = series.chapters.filter { model.state.progress[$0.id] != nil }.count
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 14) {
                        CoverView(url: model.cover(for: series), referer: series.chapters.first)
                            .frame(width: 64, height: 91).clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(series.title).font(.headline).lineLimit(2)
                            Label(series.url.host?.replacingOccurrences(of: "www.", with: "") ?? "", systemImage: "globe")
                                .font(.footnote).foregroundStyle(.secondary)
                            Text("\(series.chapters.count) chapters · progress on \(tracked)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let message {
                        Label(message, systemImage: "info.circle").font(.footnote).foregroundStyle(Eclipse.highlight)
                    }
                    group("Same site, new address", detail: "Sites often move domains. Enter the new one and every chapter follows, progress included.") {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.swap").foregroundStyle(.secondary)
                            TextField("new-address.com", text: $address)
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("Move") {
                                if model.moveSite(series, to: address) { dismiss() }
                                else { message = "That doesn’t look like a web address." }
                            }
                            .fontWeight(.semibold).disabled(WebLink.parse(address) == nil)
                        }
                        .padding(.horizontal, 14).frame(height: 50).eclipseCard(cornerRadius: 14)
                    }
                    group("Find it on another site", detail: "Pick the same series anywhere; chapters you’ve read stay read.") {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("Title", text: $query).submitLabel(.search).onSubmit(runSearch)
                            Button("Search", action: runSearch).fontWeight(.semibold)
                        }
                        .padding(.horizontal, 14).frame(height: 50).eclipseCard(cornerRadius: 14)
                        GlobalSearchResults(search: search, busyID: busyID, showLibrary: false) { item in choose(item.url, id: item.id) }
                        HStack(spacing: 8) {
                            Image(systemName: "link").foregroundStyle(.secondary)
                            TextField("Or paste the series link", text: $link)
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("Use") { if let url = WebLink.parse(link) { choose(url, id: url.absoluteString) } }
                                .fontWeight(.semibold).disabled(WebLink.parse(link) == nil || busyID != nil)
                        }
                        .padding(.horizontal, 14).frame(height: 50).eclipseCard(cornerRadius: 14)
                    }
                }
                .padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
            }
            .background(EclipseBackground())
            .navigationTitle("Migrate").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { search.cancel(); dismiss() } } }
            .task { if search.sections.isEmpty { runSearch() } }
            .sheet(item: $candidate) { item in
                MigrateConfirm(series: series, item: item, cancel: { candidate = nil }) {
                    model.migrate(series, to: item.url, found: item.found)
                    candidate = nil
                    search.cancel()
                    dismiss()
                }
                .environmentObject(model)
                .presentationDetents([.medium])
            }
        }
        .preferredColorScheme(.dark)
    }
    private func group<Content: View>(_ title: String, detail: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.bold))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            content()
        }
    }
    private func runSearch() {
        let here = series.url.host.map(LinkedSource.root) ?? ""
        let sources = GlobalSearchModel.sources(saved: model.state.sites ?? []).filter { LinkedSource.root($0.host) != here }
        search.run(query, sources: sources)
    }
    private func choose(_ url: URL, id: String) {
        guard busyID == nil else { return }
        busyID = id; message = nil
        Task {
            defer { busyID = nil }
            do {
                let found = try await model.inspect(url)
                if found.chapters.isEmpty { message = "No chapter list on that page. Pick the series page itself."; return }
                candidate = Candidate(url: url, found: found)
            } catch {
                message = "Couldn’t read that page: \(error.localizedDescription)"
            }
        }
    }
}

/// "Move to …?" with how much reading progress carries over.
private struct MigrateConfirm: View {
    @EnvironmentObject private var model: LibraryModel
    let series: MangaSeries
    let item: MigrateSheet.Candidate
    let cancel: () -> Void
    let move: () -> Void
    var body: some View {
        let match = model.migrationMatches(series, to: item.found)
        VStack(alignment: .leading, spacing: 16) {
            Text("Move to \(item.url.host?.replacingOccurrences(of: "www.", with: "") ?? "this site")?").font(.title3.weight(.bold))
            HStack(spacing: 14) {
                CoverView(url: item.found.cover, referer: item.found.chapters.first)
                    .frame(width: 70, height: 100).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.found.title).font(.headline).lineLimit(2)
                    Label("\(item.found.chapters.count) chapters", systemImage: "list.number").font(.footnote).foregroundStyle(.secondary)
                    Label(match.total == 0 ? "No reading progress to move" : "Progress on \(match.matched) of \(match.total) chapters carries over",
                          systemImage: "checkmark.circle").font(.footnote).foregroundStyle(match.matched == match.total ? Eclipse.highlight : .orange)
                }
            }
            Text("Your cover choice, reading style and place in the library stay. Downloads from the old site are removed.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button(action: cancel) {
                    Text("Back").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 46)
                        .background(Eclipse.surfaceHigh, in: RoundedRectangle(cornerRadius: 14))
                }
                Button(action: move) {
                    Text("Move series").font(.subheadline.weight(.bold)).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(Eclipse.highlight, in: RoundedRectangle(cornerRadius: 14))
                }
                .accessibilityIdentifier("confirmMigrate")
            }
            .buttonStyle(PressableStyle())
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(Eclipse.surface.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

/// Global search from anywhere in the app (the library's search box, say).
struct GlobalSearchSheet: View {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var search: GlobalSearchModel
    @State private var query: String
    @State private var busyID: String?
    @State private var opened: MangaSeries?
    @State private var error: String?
    /// Search the novel sources instead (with the title in its own language for Japanese sites).
    let novels: Bool
    let nativeQuery: String?
    /// Search just this site (a source id) the first time; searching again uses every site.
    @State private var site: String?
    @State private var browsing: BrowseTarget?
    @AppStorage(Features.booksKey) private var booksOn = false
    init(query: String, novels: Bool = false, nativeQuery: String? = nil, site: String? = nil) {
        _query = State(initialValue: query); self.novels = novels; self.nativeQuery = nativeQuery
        _site = State(initialValue: site)
        _search = StateObject(wrappedValue: GlobalSearchModel.resumable(for: "\(query)|\(novels)|\(site ?? "")"))
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Title", text: $query).submitLabel(.search).onSubmit { site = nil; run() }
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    .padding(.horizontal, 14).frame(height: 50).eclipseCard(cornerRadius: 14)
                    HStack { Spacer(); SearchSitesMenu(search: search) }
                    if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
                    if !novels, booksOn, !search.query.isEmpty {
                        BooksBrowseSection(browsing: $browsing, opened: $opened, externalQuery: search.query)
                    }
                    GlobalSearchResults(search: search, busyID: busyID) { item in open(item) }
                }
                .padding(20).frame(maxWidth: 1280).frame(maxWidth: .infinity)
            }
            .background(EclipseBackground())
            .navigationTitle(siteName.map { "Search \($0)" } ?? "Search everywhere").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { search.cancel(); GlobalSearchModel.forgetResumable(); dismiss() }.fontWeight(.semibold) }
            .task { if search.sections.isEmpty { run() } }
            .fullScreenCover(item: $browsing) { target in MangaBrowserView(start: target.url).environmentObject(model) }
            .sheet(item: $opened) { series in SeriesSheet(series: series).environmentObject(model) }
        }
        .preferredColorScheme(.dark)
    }
    private var siteName: String? { site.flatMap { id in allSources.first { $0.id == id }?.name } }
    private var allSources: [SearchSource] {
        novels ? GlobalSearchModel.sources(saved: model.state.sites ?? [], novels: true)
            : GlobalSearchModel.sources(saved: model.sources) + (Features.novelsOn ? GlobalSearchModel.sources(saved: model.sources, novels: true) : [])
    }
    private func run() {
        error = nil
        var queries: [String: String] = [:]
        if novels, let native = nativeQuery { for id in ["syosetu", "kakuyomu"] { queries[id] = QuoteFeed.searchable(native: native) } }
        search.run(query, sources: allSources, queries: queries, only: site)
    }
    private func open(_ item: DiscoverItem) {
        if let owned = model.series(id: item.id) ?? model.allSeries.first(where: { $0.url == item.url }) { opened = owned; return }
        guard busyID == nil else { return }
        busyID = item.id
        Task {
            defer { busyID = nil }
            do {
                if case .series(let series, _) = try await model.addLink(item.url.absoluteString, title: item.title, addToShelf: false) { opened = series }
            } catch { self.error = "Couldn’t open \(item.title): \(error.localizedDescription)" }
        }
    }
}

/// "Similar series": what AniList readers recommend for this one (Neko-style), best rated first.
/// Tap one to find it on every site.
struct SimilarSheet: View {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    let title: String
    @State private var items: [AniListMedia] = []
    @State private var matched: String?
    @State private var loading = true
    @State private var failure: String?
    @State private var searching: LibraryView.QuoteSearch?
    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let columns = max(2, Int((geometry.size.width - 24) / 128))
                ScrollView {
                    if loading {
                        ProgressView().padding(.top, 60).frame(maxWidth: .infinity)
                    } else if let failure {
                        ContentUnavailableView("Couldn’t load recommendations", systemImage: "wifi.exclamationmark", description: Text(failure))
                    } else if items.isEmpty {
                        ContentUnavailableView("No recommendations yet", systemImage: "sparkles",
                                               description: Text("AniList readers haven’t recommended anything for \(matched ?? title) yet."))
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: columns), spacing: 16) {
                            ForEach(items) { item in
                                Button { searching = LibraryView.QuoteSearch(query: item.title) } label: { card(item) }
                                    .buttonStyle(PressableStyle())
                            }
                        }
                        .padding(12)
                        Text("Recommendations from AniList readers. Tap one to find it on every site.")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 20)
                    }
                }
            }
            .background(EclipseBackground())
            .navigationTitle("Like \(matched ?? title)").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $searching) { item in GlobalSearchSheet(query: item.query).environmentObject(model) }
            .task { await load() }
        }
    }
    private func card(_ item: AniListMedia) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            CoverView(url: item.cover, referer: nil)
                .aspectRatio(0.7, contentMode: .fill)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topTrailing) {
                    if let score = item.score {
                        Text("\(score)%").font(.caption2.weight(.heavy)).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.black.opacity(0.7), in: Capsule()).padding(6)
                    }
                }
            Text(item.title).font(.footnote.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
            Text([item.kind, item.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
    }
    private func load() async {
        defer { loading = false }
        do {
            let data = try await AniList.post(AniListAPI.similarQuery, variables: ["search": title], auth: false)
            let result = try AniListAPI.parseSimilar(data)
            matched = result.matched
            items = result.items
        } catch {
            failure = error.localizedDescription
        }
    }
}


/// The one place to choose which sites a search uses: a checklist in a dropdown beside the results.
struct SearchSitesMenu: View {
    @ObservedObject var search: GlobalSearchModel
    var body: some View {
        let total = search.candidates.count
        let on = search.candidates.filter { !search.excluded.contains($0.id) }.count
        Menu {
            Button("All sites", systemImage: "checkmark.circle") { search.setAll(true) }
            Button("No sites", systemImage: "circle") { search.setAll(false) }
            Divider()
            ForEach(search.candidates) { source in
                Toggle(isOn: Binding(get: { !search.excluded.contains(source.id) },
                                     set: { search.setIncluded(source, $0) })) {
                    Text(source.name)
                    Text(source.host)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                Text(on == total ? "All \(total) sites" : "\(on) of \(total) sites")
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Eclipse.surfaceHigh, in: Capsule())
        }
        .menuActionDismissBehavior(.disabled)
        .disabled(total == 0)
        .accessibilityLabel("Sites to search")
    }
}

/// Text first, icon after it (for "Try in browser ▾").
struct TrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon.font(.caption2.weight(.bold)) }
    }
}


/// "Searching 51 sites… 14 done", with a thin bar: what's still running, without a placeholder row per site.
struct SearchProgressLine: View {
    let total: Int
    let done: Int
    let found: Int
    var noun = "site"
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Searching \(total) \(noun)\(total == 1 ? "" : "s")… \(done) done").font(.subheadline.weight(.semibold))
                Spacer()
                if found > 0 { Text("\(found) with results").font(.footnote).foregroundStyle(.secondary) }
            }
            ProgressView(value: Double(done), total: Double(max(total, 1))).tint(Eclipse.highlight)
        }
        .padding(.horizontal, 14).padding(.vertical, 12).eclipseCard(cornerRadius: 12)
        .animation(.easeOut(duration: 0.2), value: done)
        .accessibilityElement(children: .combine)
    }
}
