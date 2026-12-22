import SwiftUI

struct ReaderView: View {
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismissPresentation
    @Environment(\.closeReader) private var closeReader
    /// Closes the reader however it was shown.
    private func dismiss() { if let closeReader { closeReader() } else { dismissPresentation() } }
    @Environment(\.scenePhase) private var phase
    @State private var chapter: Chapter
    @State private var pages: [MangaPage] = []
    @State private var page = 0
    @State private var scrub: Int?
    @State private var readerGeneration = 0
    @State private var returnChapter: Chapter?
    @State private var returnPage: Int?
    @State private var loading = true
    @State private var failure: String?
    @State private var controls = true
    /// The NEXT chapter pill on the last page (shown for a few seconds after you get there).
    @State private var nextOffer = false
    /// The page number, shown briefly after each page turn.
    @State private var pageBadge = false
    /// Bumped when you go past the last page, to bring the NEXT pill back for a few seconds.
    @State private var endNonce = 0
    /// Pages i that form one picture with page i + 1 (and whether that pair is flipped).
    @State private var joined: [Int: Bool] = [:]
    @State private var settings = false
    @State private var website = false
    @State private var end = false
    @State private var retry = 0
    @State private var wide = Set<Int>()
    /// Split spreads: the chapter's pages as published, and for each shown page the published one it came from.
    @State private var published: [MangaPage] = []
    @State private var origin: [Int] = []
    @State private var dimming = 0.0
    @AppStorage("readerWarmth") private var warmth = 0.0
    @AppStorage("keepScreenOn") private var keepScreenOn = true
    /// Rotation lock: while on, the reader stays the way the screen faced when it was locked.
    @AppStorage("readerRotationLock") private var rotationLocked = false
    /// Whether the reader is wide enough to show two pages side by side (kept for progress, which
    /// is saved outside the layout pass).
    @State private var pairing = false
    @AppStorage("readerPageNumber") private var showPageNumber = true
    @AppStorage("pageHaptics") private var haptics = true
    @State private var lastActivity = Date()
    @State private var webtoon = false
    @StateObject private var translator = TranslateModel()
    @State private var handle = ReaderHandle()
    @StateObject private var speaker = PassageSpeaker()
    @State private var spokenBubbles: [String] = []
    @State private var speechTask: Task<Void, Never>?
    @State private var scanNonce = 0
    @State private var tallPages = 0
    @State private var pickingCover = false
    @State private var toast: String?
    @State private var autoScrolling = false
    @AppStorage("autoScrollSpeed") private var autoSpeed = 95.0
    /// Global (manga) settings adjusted for this series' style: manhwa scrolls vertically,
    /// comics read left to right. Tall strips switch to vertical even before a style is known.
    private var effective: ReaderPreferences {
        let seriesID = library.seriesID(for: chapter)
        var style = library.style(for: seriesID)
        if webtoon && (library.preferences.autoWebtoon ?? true) && library.styleOverride(seriesID) == .automatic && !style.scrolls { style = .webtoon }
        var prefs = library.preferences.applying(style)
        if let choice = library.state.seriesEnhance?[seriesID] {
            prefs.enhance = choice
        }
        return prefs
    }
    /// Only real webtoon strips (much taller than a printed page, even after margin trimming) count.
    /// The built-in Berserk source is manga and is never switched automatically.
    private func markWebtoon() {
        guard !webtoon, library.seriesID(for: chapter) != LibraryModel.berserkID else { return }
        webtoon = true
        let seriesID = library.seriesID(for: chapter)
        if library.styleOverride(seriesID) == .automatic && (library.preferences.autoWebtoon ?? true) {
            if !library.style(for: seriesID).scrolls { library.rememberDetected(.webtoon, for: seriesID) }
        }
    }
    init(chapter: Chapter) { _chapter = State(initialValue: chapter) }
    private var prefetchKey: String { "\(chapter.id)-\(page)-\(phase == .active)-\(pages.count)" }
    var body: some View {
        // Books read as books; everything else in the page reader.
        Group {
        if BookLink.isBook(chapter) {
            BookReaderView(chapter: chapter)
        } else if library.isNovelChapter(chapter) {
            NovelReaderView(chapter: chapter)
        } else {
            mangaBody
        }
        }.id(readerGeneration)
        .safeAreaInset(edge: .bottom) {
            if let mark = library.bookmarkReturn {
                HStack {
                    Button("Return to previous reading position") {
                        library.bookmarkReturn = nil
                        if let target = library.prepareToOpen(mark, remember: false) {
                            chapter = target; retry += 1; readerGeneration += 1
                        }
                    }
                    Button("Dismiss") { library.bookmarkReturn = nil }
                }.font(.footnote).padding(6)
            }
        }
        .onDisappear { library.bookmarkReturn = nil }
    }
    private var mangaBody: some View {
        GeometryReader { geometry in
            let groups = ReadingOrder.groups(count: pages.count, landscape: ReadingOrder.canPair(width: geometry.size.width, height: geometry.size.height),
                spreads: effective.landscapeSpreads, wide: effective.detectWidePages ? wide : [],
                shifted: library.spreadsShifted(library.seriesID(for: chapter)), joined: joined)
            let showBars = controls || failure != nil || loading
            ZStack {
                ZStack {
                    Color(uiColor: (library.preferences.backdrop ?? .black).uiColor)
                    if loading {
                        VStack(spacing: 14) {
                            EclipseMark(size: 44).symbolEffectPulse()
                            Text("Opening \(ChapterText.split(chapter.title).name)…").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }.padding(.horizontal, 32)
                    } else if let failure {
                        VStack(spacing: 16) {
                            SourceNotice(message: failure) { retry += 1 }
                            if chapter.url.scheme == "https" {
                                Button("Open in browser", systemImage: "safari") { website = true }
                                    .buttonStyle(.borderedProminent).tint(Eclipse.accent)
                            }
                        }.padding(24).frame(maxWidth: 520)
                    } else {
                        ReaderSurface(pages: pages, groups: groups, chapter: chapter, pipeline: library.pipeline,
                            preferences: effective, handle: handle, page: $page,
                            tap: { x in tapped(at: x, groups: groups) },
                            dimensions: { index, ratio in
                                let portrait = !ReadingOrder.canPair(width: geometry.size.width, height: geometry.size.height)
                                if ratio > 1.15 && portrait && effective.mode == .paged && (library.preferences.splitSpreads ?? false) {
                                    split(index)
                                } else if ratio > 1.15 && effective.detectWidePages { wide.insert(index) }
                                if ratio < 0.36 { tallPages += 1; if tallPages >= 3 || pages.count == 1 { markWebtoon() } }
                            },
                            beyondEnd: { end = true })
                    }
                    Color(red: 1.0, green: 0.62, blue: 0.32).opacity(warmth).blendMode(.multiply).allowsHitTesting(false)
                    Color.black.opacity(dimming).allowsHitTesting(false)
                    if translator.active && !pages.isEmpty {
                        GeometryReader { area in
                            TranslationOverlay(model: translator, size: area.size)
                                .task(id: "\(chapter.id)|\(page)|\(Int(area.size.width))x\(Int(area.size.height))|\(scanNonce)") {
                                    await translator.scan(handle: handle, size: area.size)
                                }
                        }
                    }
                }
                // Artwork uses the whole screen, like Mihon: pages are centred in the full display
                // (including under the Duo's status column) instead of being pushed to one side.
                .ignoresSafeArea()

                // Controls float over the page so it never resizes when they appear.
                VStack(spacing: 0) {
                    if showBars {
                        readerHeader.transition(.move(edge: .top).combined(with: .opacity))
                    }
                    Spacer(minLength: 0)
                    if translator.active {
                        if translator.presentation == .list { TranslationPanel(model: translator) }
                        TranslationBar(model: translator) { scanNonce += 1 }
                    }
                    VStack(spacing: 12) {
                        // The last page: the NEXT chapter pill shows for a few seconds when you get there,
                        // and comes and goes with the controls when you tap the page. It never stays over
                        // the art and notes at the bottom of the last page on its own.
                        if !pages.isEmpty, nextOffer || showBars, page >= pages.count - 1, let next = library.next(after: chapter) {
                            Button {
                                library.record(chapter, page: max(0, publishedCount - 1), count: publishedCount, completed: true)
                                open(next)
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("NEXT").font(.caption2.weight(.heavy)).tracking(1.2).foregroundStyle(.black.opacity(0.6))
                                        Text(ChapterText.split(next.title).name).font(.subheadline.weight(.bold)).lineLimit(1)
                                    }
                                    Image(systemName: "arrow.right").font(.subheadline.weight(.heavy))
                                }
                                .foregroundStyle(.black)
                                .padding(.horizontal, 18).frame(height: 52)
                                .background(Eclipse.highlight, in: Capsule())
                                .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                            }
                            .buttonStyle(PressableStyle())
                            .padding(.bottom, showBars ? 0 : 18)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                            .accessibilityLabel("Next chapter, \(next.title)")
                        }
                        if showBars && !pages.isEmpty {
                            navigationBar(groups: groups).transition(.move(edge: .bottom).combined(with: .opacity))
                        } else if !pages.isEmpty && showPageNumber && pageBadge && !(nextOffer && page >= pages.count - 1) {
                            // The page number shows for a moment after each turn, then gets out of the
                            // way so it never sits over lettering.
                            Text("\(page + 1) / \(pages.count)")
                                .font(.caption.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(.black.opacity(0.45), in: Capsule())
                                .padding(.bottom, 6)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                                .transition(.opacity)
                        }
                    }
                }
            }.foregroundStyle(.white)
                .statusBarHidden(!showBars)
                .persistentSystemOverlays(showBars ? .automatic : .hidden)
                .animation(.snappy(duration: 0.22), value: showBars)
                .animation(.easeInOut(duration: 0.3), value: nextOffer)
                .animation(.easeInOut(duration: 0.25), value: pageBadge)
                .onReceive(NotificationCenter.default.publisher(for: PageEdges.found)) { note in
                    guard let id = note.object as? String, let index = pages.firstIndex(where: { $0.id == id }) else { return }
                    findSpread(around: index)
                }
                .task(id: "\(chapter.id)|\(page)") {
                    pageBadge = true
                    do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
                    pageBadge = false
                }
                .task(id: "\(chapter.id)|\(!pages.isEmpty && page >= pages.count - 1)|\(endNonce)") {
                    guard !pages.isEmpty, page >= pages.count - 1 else { nextOffer = false; return }
                    nextOffer = true
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    nextOffer = false
                }
                .task(id: "\(chapter.id)-\(retry)") { await load() }
                .task(id: prefetchKey) {
                    guard phase == .active, !pages.isEmpty else { return }
                    let last = groups.first(where: { $0.indices.contains(page) })?.indices.last ?? page
                    let start = min(last + 1, pages.count)
                    await library.pipeline.prefetch(Array(pages.dropFirst(start).prefix(2)), chapter: chapter)
                }
                .onChange(of: ReadingOrder.canPair(width: geometry.size.width, height: geometry.size.height), initial: true) { _, landscape in
                    pairing = landscape
                    if landscape { unsplit() }
                }
                .background(KeyTurnCatcher().frame(width: 0, height: 0))
                .onReceive(NotificationCenter.default.publisher(for: PageTurnInput.notification)) { note in
                    keyTurn(note.userInfo, groups: groups)
                }
                .userActivity(Handoff.readingType, isActive: !pages.isEmpty) { activity in
                    activity.title = chapter.title
                    activity.userInfo = ["chapter": chapter.id, "page": publishedPage, "count": publishedCount]
                    activity.isEligibleForHandoff = true
                }
                .onChange(of: page) { _, _ in stopSpeech(); logTime(); remember() }
                .onChange(of: phase) { _, phase in
                    if phase != .active { logTime(); remember() } else { lastActivity = Date() }
                }
                .onDisappear { stopSpeech(); logTime(); remember(); UIApplication.shared.isIdleTimerDisabled = false; OrientationLock.release() }
                .onAppear {
                    lastActivity = Date(); UIApplication.shared.isIdleTimerDisabled = keepScreenOn
                    if rotationLocked { OrientationLock.hold() }
                }
                // Page-turn haptics come from the page turner itself (ReaderContainerController),
                // at the moment the page lands.
                .sheet(isPresented: $settings) {
                    NavigationStack {
                        Form {
                            Section {
                                Picker("This series reads as", selection: Binding(
                                    get: { library.styleOverride(library.seriesID(for: chapter)) },
                                    set: { library.setStyle($0, for: library.seriesID(for: chapter)) })) {
                                    ForEach(ReadingStyle.allCases, id: \.self) { style in
                                        Label(style.title, systemImage: style.symbol).tag(style)
                                    }
                                }
                            } footer: {
                                Text("Now: \(library.style(for: library.seriesID(for: chapter)).title) · \(library.style(for: library.seriesID(for: chapter)).detail). The settings below are your manga defaults.")
                            }
                            Section {
                                NavigationLink { GuideView() } label: { Label("What do these do?", systemImage: "questionmark.circle") }
                            }
                            ReaderPreferencesForm(preferences: Binding(get: { library.preferences }, set: { library.preferences = $0 }))
                            Section {
                                LabeledSlider(title: "Dim artwork", symbol: "sun.min", value: $dimming, range: 0...0.7)
                                LabeledSlider(title: "Warm filter", symbol: "flame", value: $warmth, range: 0...0.6)
                            } header: {
                                Text("Screen dimming")
                            } footer: {
                                Text("Dim artwork darkens the pages for this reading session. The warm filter tints them amber for night reading and stays on until you turn it down. Both apply inside the reader only.")
                            }
                        }.eclipseToggles().navigationTitle("Reader settings").navigationBarTitleDisplayMode(.inline)
                            .toolbar { Button("Done") { settings = false } }
                    }.preferredColorScheme(.dark)
                }
                .sheet(isPresented: $website) { WebsiteView(url: chapter.url) }
                .onReceive(NotificationCenter.default.publisher(for: ZoomPageView.useAsCover)) { note in
                    guard let index = note.userInfo?["index"] as? Int, pages.indices.contains(index) else { return }
                    let current = pages[index]
                    let seriesID = library.seriesID(for: chapter)
                    let source = chapter
                    Task {
                        do {
                            try await library.chooseCoverPage(current, seriesID: seriesID, chapter: source)
                            flash("Cover updated")
                        } catch { flash("Couldn’t use this page") }
                    }
                }
                .sheet(isPresented: $pickingCover) {
                    if let series = library.series(id: library.seriesID(for: chapter)) {
                        CoverPicker(series: series).environmentObject(library)
                    }
                }
                .overlay(alignment: .top) {
                    if let toast {
                        Label(toast, systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 10)
                            .readerGlass(Capsule())
                            .padding(.top, 70)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .sheet(item: $translator.editing) { block in TranslationEditor(model: translator, block: block) }
                .translationRunner(translator)
                .onChange(of: chapter.id) { _, _ in translator.clear(); autoScrolling = false }
                // Raw series you pinned translate on their own, chapter after chapter.
                .task(id: chapter.id) {
                    let id = library.seriesID(for: chapter)
                    translator.seriesID = id
                    translator.always = TranslateModel.isAlways(id)
                    if translator.always && !translator.active {
                        translator.targetCode = library.preferences.translateTarget ?? "en"
                        translator.active = true; scanNonce += 1
                    }
                }
                .onChange(of: autoSpeed) { _, speed in
                    // New speed applies straight away while gliding.
                    if autoScrolling, let reader = handle.controller as? ReaderContainerController {
                        reader.setAutoScroll(speed)
                    }
                }
                .onChange(of: end) { _, reached in
                    // Going past the last page brings up the NEXT pill (no menu).
                    guard reached else { return }
                    end = false
                    if library.next(after: chapter) != nil {
                        endNonce += 1
                    } else {
                        flash("That's the latest chapter")
                    }
                }
        }.background(Color(uiColor: (library.preferences.backdrop ?? .black).uiColor))
    }
    private var seriesTitle: String? {
        library.series(id: library.seriesID(for: chapter))?.title
    }
    private var readerHeader: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44)
                    .contentShape(Circle()).readerGlass(Circle())
            }.accessibilityLabel("Close reader")
            VStack(alignment: .leading, spacing: 1) {
                if let seriesTitle {
                    Text(seriesTitle).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Text(ChapterText.split(chapter.title).name).font(.subheadline.weight(.bold)).lineLimit(1)
            }
            .padding(.horizontal, 16).frame(height: 44).readerGlass(Capsule())
            Spacer(minLength: 0)
            HStack(spacing: 0) {
            Button {
                translator.targetCode = library.preferences.translateTarget ?? "en"
                if translator.active { translator.active = false; translator.clear() } else { translator.active = true; scanNonce += 1 }
            } label: {
                Image(systemName: translator.active ? "character.bubble.fill" : "character.bubble")
                    .foregroundStyle(translator.active ? Eclipse.highlight : .white)
                    .frame(width: 44, height: 44)
            }.accessibilityLabel(translator.active ? "Turn off translation" : "Translate this page")
                .accessibilityIdentifier("translatePage")
            Button { toggleBookmark() } label: {
                Image(systemName: pageBookmark == nil ? "bookmark" : "bookmark.fill")
                    .foregroundStyle(pageBookmark == nil ? .white : Eclipse.highlight)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(pageBookmark == nil ? "Bookmark this page" : "Remove bookmark")
            .disabled(pages.isEmpty)
            Menu {
                if chapter.url.scheme == "https" { Button("Open in browser", systemImage: "safari") { website = true } }
                Button("Reload chapter", systemImage: "arrow.clockwise") { retry += 1 }
                if library.canDownload(chapter) && !library.isDownloaded(chapter) && library.downloads[chapter.id] == nil {
                    Button("Download chapter", systemImage: "arrow.down.circle") { library.download([chapter]) }
                }
                Button("Read speech bubbles aloud", systemImage: "speaker.wave.2") {
                    stopSpeech()
                    guard let image = handle.snapshot() else { return }
                    speechTask = Task {
                        let blocks = await TextRecognizer.blocks(in: image, size: image.size, rightToLeft: effective.direction == .rightToLeft)
                        guard !Task.isCancelled else { return }
                        spokenBubbles = blocks.map { $0.original }
                        if spokenBubbles.isEmpty { flash("No readable text found") }
                        else { speaker.start(spokenBubbles) }
                    }
                }
                if !spokenBubbles.isEmpty {
                    Button("Previous bubble") { speaker.play(max(0, speaker.position - 1)) }
                    Button("Next bubble") { speaker.play(speaker.position + 1) }
                    Button("Stop reading aloud") { stopSpeech() }
                }
                if let previous = returnChapter {
                    Button("Return to " + previous.title) { open(previous); returnChapter = nil }
                }
                Menu("Enhance scans for this series") {
                    let seriesID = library.seriesID(for: chapter)
                    let current = library.state.seriesEnhance?[seriesID]
                    let choices: [(label: String, value: Bool?)] = [("Use global setting", nil), ("Off", false), ("On", true)]
                    ForEach(choices.indices, id: \.self) { i in
                        let label = choices[i].label, value = choices[i].value
                        Button {
                            var overrides = library.state.seriesEnhance ?? [:]
                            overrides[seriesID] = value
                            library.state.seriesEnhance = overrides
                            library.save()
                        } label: {
                            if current == value { Label(label, systemImage: "checkmark") } else { Text(label) }
                        }
                    }
                }
                Button("Copy reader report", systemImage: "doc.on.doc") {
                    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
                    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
                    let source = chapter.url.scheme == "https" ? chapter.url.host ?? "Website" : "Local"
                    let dimensions = pages[safe: page].map { "\(Int($0.width ?? 0)) × \(Int($0.height ?? 0))" } ?? "unknown"
                    UIPasteboard.general.string = "EclipseReader \(version) (\(build))\nSource: \(source)\nPage: \(page + 1)/\(pages.count)\nPublished dimensions: \(dimensions)\n\(handle.diagnostics(page: page))\nMode: \(effective.mode)\nEnhance: \(effective.enhance ?? true)\nChapter load failed: \(failure != nil)"
                    flash("Reader report copied")
                }
                if library.isDownloaded(chapter), let index = origin[safe: page] ?? (pages.indices.contains(page) ? page : nil) {
                    Button("Repair offline page", systemImage: "wrench") {
                        let target = chapter
                        Task {
                            do {
                                try await library.repairOfflinePage(target, index: index)
                                if target.id == chapter.id { retry += 1; flash("Offline page repaired") }
                            } catch { flash(error.localizedDescription) }
                        }
                    }
                }
                Section("Cover") {
                    if pages.indices.contains(page) {
                        Button("Use this page as cover", systemImage: "photo") {
                            let current = pages[page]
                            let seriesID = library.seriesID(for: chapter)
                            let source = chapter
                            Task {
                                do {
                                    try await library.chooseCoverPage(current, seriesID: seriesID, chapter: source)
                                    flash("Cover updated")
                                } catch { flash("Couldn’t use this page: \(error.localizedDescription)") }
                            }
                        }
                    }
                    Button("Change cover…", systemImage: "photo.on.rectangle.angled") { pickingCover = true }
                }
                if chapter.url.scheme == "https" {
                    ShareLink(item: chapter.url) { Label("Share link", systemImage: "square.and.arrow.up") }
                }
            } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                .accessibilityLabel("Reader options")
            }
            .padding(.horizontal, 4).readerGlass(Capsule())
        }
        .font(.title3)
        .padding(.horizontal, 12).padding(.vertical, 6)
        // The page fades out behind the controls instead of being cut off by a bar.
        .background(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom)
                .padding(.bottom, -36).ignoresSafeArea(edges: [.top, .horizontal]).allowsHitTesting(false)
        }
    }
    /// Page slider between previous/next chapter buttons; flipped for right-to-left manga so
    /// the slider moves the same way the pages do. Below it, quick settings.
    private func navigationBar(groups: [PageGroup]) -> some View {
        let rtl = effective.mode == .paged && effective.direction == .rightToLeft
        let previous = library.previous(before: chapter)
        let next = library.next(after: chapter)
        return VStack(spacing: 10) {
            if let scrub, pages.indices.contains(scrub) {
                PageScrubStrip(pages: pages, target: scrub, chapter: chapter, pipeline: library.pipeline, rightToLeft: rtl)
            } else if let previous = returnPage, pages.indices.contains(previous) {
                Button("Return to page \(previous + 1)") { returnPage = nil; page = previous }
            }
            HStack(spacing: 10) {
                chapterButton("backward.end.fill", "Previous chapter", enabled: previous != nil) { if let previous { open(previous) } }
                HStack(spacing: 10) {
                    Text("\((scrub ?? page) + 1)").monospacedDigit().font(.footnote.weight(.semibold)).frame(minWidth: 22)
                        .accessibilityLabel("Page \(page + 1) of \(pages.count)").accessibilityIdentifier("logicalPage")
                    Slider(value: Binding(get: { Double(scrub ?? page) }, set: { value in
                        if scrub == nil { returnPage = page }
                        scrub = Int(value.rounded())
                    }), in: 0...Double(max(1, pages.count - 1)), step: 1, onEditingChanged: { active in
                        if active { returnPage = page; scrub = page }
                        else if let target = scrub { page = target; scrub = nil }
                    })
                        .tint(Eclipse.accent)
                        .disabled(pages.count <= 1).accessibilityLabel("Page position")
                        .accessibilityAdjustableAction { direction in
                            returnPage = page; scrub = nil
                            page = min(max(0, pages.count - 1), max(0, page + (direction == .increment ? 1 : -1)))
                        }
                    Text("\(pages.count)").monospacedDigit().font(.footnote).foregroundStyle(.secondary).frame(minWidth: 22)
                }
                .padding(.horizontal, 14).frame(height: 44)
                .background(Color.white.opacity(0.1), in: Capsule())
                chapterButton("forward.end.fill", "Next chapter", enabled: next != nil) { if let next { open(next) } }
            }
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            HStack(spacing: 0) {
                Menu {
                    Picker("This series reads as", selection: Binding(
                        get: { library.styleOverride(library.seriesID(for: chapter)) },
                        set: { library.setStyle($0, for: library.seriesID(for: chapter)) })) {
                        ForEach(ReadingStyle.allCases, id: \.self) { style in
                            Label(style.title, systemImage: style.symbol).tag(style)
                        }
                    }
                } label: { quickLabel(effective.mode == .vertical ? "arrow.up.and.down.text.horizontal" : "book.pages", effective.mode == .vertical ? "Scroll" : (rtl ? "RTL" : "LTR")) }
                    .accessibilityLabel("Reading mode")
                if effective.mode == .vertical {
                    Menu {
                        Picker("Speed", selection: $autoSpeed) {
                            ForEach(Self.speeds, id: \.1) { speed in Text(speed.0).tag(speed.1) }
                        }
                    } label: {
                        quickLabel(autoScrolling ? "pause.circle.fill" : "play.circle", autoScrolling ? "Pause" : "Auto", on: autoScrolling)
                    } primaryAction: {
                        toggleAutoScroll()
                    }
                    .accessibilityLabel(autoScrolling ? "Pause auto-scroll" : "Auto-scroll. Touch and hold for speed")
                    Button { library.preferences.verticalGap = !(library.preferences.verticalGap ?? false) } label: {
                        quickLabel("rectangle.split.1x2", "Gap", on: library.preferences.verticalGap ?? false)
                    }.accessibilityLabel("Gap between pages")
                }
                if effective.mode == .paged, groups.contains(where: { $0.indices.count == 2 }) || library.spreadsShifted(library.seriesID(for: chapter)) {
                    let seriesID = library.seriesID(for: chapter)
                    let shifted = library.spreadsShifted(seriesID)
                    Button {
                        library.setSpreadsShifted(!shifted, for: seriesID)
                        flash(shifted ? "Pages paired from the first page" : "Pairing shifted by one page for this series")
                    } label: { quickLabel("rectangle.split.2x1", "Pairs", on: shifted) }
                        .accessibilityLabel(shifted ? "Pair pages from the first page" : "Shift page pairing by one page")
                        .accessibilityIdentifier("shiftPairing")
                }
                Button { warmth = warmth > 0 ? 0 : 0.3 } label: { quickLabel("moon.haze", "Warm", on: warmth > 0) }
                    .accessibilityLabel("Warm night filter")
                Button {
                    rotationLocked.toggle()
                    if rotationLocked { OrientationLock.hold(); flash("Rotation locked in \(OrientationLock.heldName)") }
                    else { OrientationLock.release(); flash("Rotation unlocked") }
                } label: { quickLabel(rotationLocked ? "lock.rotation" : "lock.rotation.open", "Rotate", on: rotationLocked) }
                    .accessibilityLabel(rotationLocked ? "Unlock rotation" : "Lock rotation")
                    .accessibilityIdentifier("rotationLock")
                Button { settings = true } label: { quickLabel("slider.horizontal.3", "Settings") }
                    .accessibilityLabel("Reading settings")
            }
        }
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
        .readerGlass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .frame(maxWidth: 620)
        .padding(.horizontal, 10).padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                .padding(.top, -36).ignoresSafeArea(edges: [.bottom, .horizontal]).allowsHitTesting(false)
        }
    }
    private func chapterButton(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                .frame(width: 44, height: 44).background(Color.white.opacity(0.1), in: Circle())
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }
    private func quickLabel(_ symbol: String, _ title: String, on: Bool = false) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
            Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(on ? Eclipse.highlight : .white)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
    private func flash(_ text: String) {
        withAnimation(.snappy) { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(.snappy) { if toast == text { toast = nil } }
        }
    }
    static let speeds: [(String, Double)] = [("Slow", 35), ("Relaxed", 60), ("Normal", 95), ("Fast", 150), ("Very fast", 230)]
    /// Hands-free reading for vertical strips: the strip glides at the chosen speed until you touch it.
    private func toggleAutoScroll() {
        guard let reader = handle.controller as? ReaderContainerController else { return }
        if autoScrolling {
            reader.setAutoScroll(nil)
            autoScrolling = false
        } else {
            reader.autoScrollStopped = { autoScrolling = false }
            reader.setAutoScroll(autoSpeed)
            autoScrolling = reader.isAutoScrolling
            if autoScrolling { controls = false }
        }
    }
    /// Arrow keys, space and game controllers: left/right follow the page edges, "forward" is always the next page.
    private func keyTurn(_ info: [AnyHashable: Any]?, groups: [PageGroup]) {
        guard !pages.isEmpty else { return }
        if let forward = info?["forward"] as? Bool { move(forward ? 1 : -1, groups: groups); return }
        guard let edge = info?["edge"] as? Double else { return }
        if edge == 0.5 { controls.toggle(); return }
        let leftward = edge < 0.5
        let forward = effective.mode == .vertical ? !leftward : (effective.direction == .rightToLeft ? leftward : !leftward)
        move(forward ? 1 : -1, groups: groups)
    }
    /// Reading time since the last page turn, idle gaps capped at five minutes.
    private func logTime() {
        let now = Date()
        library.logReading(seconds: min(300, now.timeIntervalSince(lastActivity)))
        lastActivity = now
    }
    /// The bookmark on the page showing, if any.
    private var pageBookmark: Bookmark? { library.bookmarks(chapterID: chapter.id).first { $0.page == page } }
    private func toggleBookmark() {
        if let existing = pageBookmark { library.removeBookmark(existing); flash("Bookmark removed"); return }
        library.addBookmark(Bookmark(seriesID: library.seriesID(for: chapter), chapterID: chapter.id, chapterTitle: chapter.title,
                                     page: page, pageCount: pages.count))
        flash("Bookmarked page \(page + 1)")
    }
    private func stopSpeech() { speechTask?.cancel(); speaker.stop(); spokenBubbles = [] }
    private func open(_ target: Chapter) {
        stopSpeech()
        remember(); returnChapter = chapter
        scrub = nil; returnPage = nil; pages = []; loading = true; chapter = target
    }
    /// Tap the left or right edge to turn the page (direction-aware), the middle to show or hide controls.
    private func tapped(at x: CGFloat, groups: [PageGroup]) {
        let zones = (library.preferences.tapZones ?? true) && effective.mode == .paged
        if zones && (x < 0.3 || x > 0.7) {
            let leftward = x < 0.3
            let forward = effective.direction == .rightToLeft ? leftward : !leftward
            if controls { controls = false }
            move(forward ? 1 : -1, groups: groups)
        } else {
            controls.toggle()
        }
    }
    /// Pairs the two halves of a spread when their facing edges join up (landscape, paged reading).
    private func findSpread(around index: Int) {
        guard effective.mode == .paged, effective.landscapeSpreads else { return }
        for first in [index - 1, index] where first >= 0 && first + 1 < pages.count {
            guard let a = PageEdges[pages[first].id], let b = PageEdges[pages[first + 1].id] else { continue }
            let result = SpreadSeam.join(a, b, rightToLeft: effective.direction == .rightToLeft)
            // A page belongs to one picture at most.
            if let result, joined[first - 1] == nil, joined[first + 1] == nil { if joined[first] != result { joined[first] = result } }
            else if result == nil, joined[first] != nil { joined[first] = nil }
        }
    }
    private func load() async {
        joined = [:]
        stopSpeech(); scrub = nil; returnPage = nil
        loading = true; failure = nil; pages = []; wide = []; origin = []; published = []
        let requested = chapter
        do {
            let result = try await library.pages(for: requested)
            try Task.checkCancellation()
            guard requested.id == chapter.id else { return }
            page = min(library.state.progress[chapter.id]?.page ?? 0, max(0, result.count - 1))
            pages = result
            library.downloadAhead(after: requested)
            let tall = result.filter { p in (p.width ?? 1) > 0 && (p.height ?? 0) / (p.width ?? 1) > 2 }.count
            if tall >= 3 { markWebtoon() }
            wide = Set(result.indices.filter { i in
                guard let w = result[i].width, let h = result[i].height, h > 0 else { return false }
                return w / h > 1.15
            })
            loading = false; remember()
            #if DEBUG
            let testing = ProcessInfo.processInfo.arguments.contains("--reader-regression")
            #else
            let testing = false
            #endif
            if !testing {
                // Show the controls briefly, then get out of the way of the artwork.
                try? await Task.sleep(for: .seconds(2.2))
                if requested.id == chapter.id && !Task.isCancelled { controls = false }
            }
        } catch is CancellationError { }
        catch let error as URLError where error.code == .cancelled { }
        catch { if !Task.isCancelled && requested.id == chapter.id { failure = error.localizedDescription; loading = false } }
    }
    /// Saves where you are. A chapter counts as read only once its last page has been on screen
    /// (in a two-page view, the last pair).
    private func remember() {
        guard !loading, !pages.isEmpty else { return }
        library.record(chapter, page: publishedPage, count: publishedCount, completed: lastPageShown)
    }
    private var lastPageShown: Bool {
        guard !pages.isEmpty else { return false }
        if page >= pages.count - 1 { return true }
        guard effective.mode == .paged else { return false }
        let groups = ReadingOrder.groups(count: pages.count, landscape: pairing, spreads: effective.landscapeSpreads,
                                         wide: effective.detectWidePages ? wide : [],
                                         shifted: library.spreadsShifted(library.seriesID(for: chapter)), joined: joined)
        return groups.last?.indices.contains(page) ?? false
    }
    /// Progress is saved against the chapter as published, so split spreads don't shift it.
    private var publishedPage: Int { origin.isEmpty ? page : (origin.indices.contains(page) ? origin[page] : page) }
    private var publishedCount: Int { origin.isEmpty ? pages.count : published.count }
    /// Shows a wide spread as two pages, in reading order (right half first for manga).
    private func split(_ index: Int) {
        guard pages.indices.contains(index), pages[index].half == nil else { return }
        if origin.isEmpty { published = pages; origin = Array(pages.indices) }
        let first: MangaPage.Half = effective.direction == .rightToLeft ? .right : .left
        let second: MangaPage.Half = first == .right ? .left : .right
        let spread = pages[index]
        pages.replaceSubrange(index...index, with: [spread.halved(first), spread.halved(second)])
        origin.insert(origin[index], at: index + 1)
        wide = Set(wide.compactMap { $0 == index ? nil : ($0 > index ? $0 + 1 : $0) })
        if page > index { page += 1 }
    }
    /// Back to whole spreads (turned to landscape, where they show side by side anyway).
    private func unsplit() {
        guard !origin.isEmpty else { return }
        let target = publishedPage
        let spreads = Set(origin.enumerated().filter { i, o in i > 0 && origin[i - 1] == o }.map(\.element))
        pages = published; origin = []; published = []
        wide = effective.detectWidePages ? spreads : []
        page = target
    }
    private func move(_ delta: Int, groups: [PageGroup]) {
        guard !groups.isEmpty else { return }
        if effective.mode == .vertical {
            if page + delta >= pages.count { end = true }
            else { page = max(0, page + delta) }
        } else if let index = groups.firstIndex(where: { $0.indices.contains(page) }) {
            if index + delta >= groups.count { end = true }
            else if index + delta >= 0 { page = groups[index + delta].id }
        }
    }
}

struct ReaderSurface: UIViewControllerRepresentable {
    let pages: [MangaPage]
    let groups: [PageGroup]
    let chapter: Chapter
    let pipeline: ImagePipeline
    let preferences: ReaderPreferences
    let handle: ReaderHandle
    @Binding var page: Int
    let tap: (CGFloat) -> Void
    let dimensions: (Int, Double) -> Void
    var beyondEnd: (() -> Void)? = nil
    func makeUIViewController(context: Context) -> ReaderContainerController {
        let controller = ReaderContainerController()
        handle.controller = controller
        return controller
    }
    func updateUIViewController(_ vc: ReaderContainerController, context: Context) {
        vc.configure(pages: pages, groups: groups, chapter: chapter, pipeline: pipeline,
                     preferences: preferences, page: page,
                     changed: { page = $0 }, tap: tap, dimensions: dimensions, beyondEnd: beyondEnd)
    }
}

/// A slider with its name, symbol and current value above it (so two sliders in a row can't be mixed up).
struct LabeledSlider: View {
    let title: String
    let symbol: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Text(value <= range.lowerBound ? "Off" : "\(Int((value - range.lowerBound) / (range.upperBound - range.lowerBound) * 100))%")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range) { Text(title) }
                .tint(Eclipse.highlight)
                .accessibilityValue(value <= range.lowerBound ? "Off" : "\(Int((value - range.lowerBound) / (range.upperBound - range.lowerBound) * 100)) percent")
        }
        .padding(.vertical, 2)
    }
}
