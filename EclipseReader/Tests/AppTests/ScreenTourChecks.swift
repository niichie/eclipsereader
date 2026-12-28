import XCTest
import SwiftUI
@testable import EclipseReader

/// Pictures of every main screen, made inside the app with the offline demo library (no network,
/// nothing copyrighted). The device-checks workflow exports them as the "screens" artifact so the
/// whole UI can be looked over. Runs only when asked for (`EclipseReaderAppTests/ScreenTourChecks`).
@MainActor
final class ScreenTourChecks: XCTestCase {
    private var model: LibraryModel!
    private var previous: LibraryModel?
    private var number = 0

    private var scene: UIWindowScene {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes[0]
    }

    override func setUp() async throws {
        previous = LibraryModel.current
        ReaderTestFixture.forced = true
        model = LibraryModel()
        // The first-launch setup would cover the library.
        UserDefaults.standard.set(true, forKey: "homeSetupDone")
    }
    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: "homeSetupDone")
        UserDefaults.standard.removeObject(forKey: "libraryShowQuote")
        ReaderTestFixture.forced = false
        LibraryModel.current = previous
    }

    private func show<V: View>(_ name: String, wait seconds: Double = 2, extra: [(String, Double)] = [], _ view: V) async throws {
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = .normal + 5
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: AnyView(view.environmentObject(model).preferredColorScheme(.dark).tint(.white)))
        window.makeKeyAndVisible()
        try await Task.sleep(for: .seconds(seconds))
        snap(name, window)
        for (label, wait) in extra {
            try await Task.sleep(for: .seconds(wait))
            snap("\(name) \(label)", window)
        }
        window.isHidden = true
        window.rootViewController = nil
    }

    private func snap(_ name: String, _ window: UIWindow) {
        number += 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = String(format: "%02d %@", number, name)
        attachment.lifetime = .keepAlways
        add(attachment)
        print("CHECK|tour|\(attachment.name ?? name) \(Int(window.bounds.width))x\(Int(window.bounds.height))")
        // Also into the log, compressed, so the pictures can be read without downloading the artifact.
        if let jpeg = image.jpegData(compressionQuality: 0.45) {
            let text = jpeg.base64EncodedString()
            var index = text.startIndex
            while index < text.endIndex {
                let end = text.index(index, offsetBy: 3000, limitedBy: text.endIndex) ?? text.endIndex
                print("CHECK|shot|\(String(format: "%02d", number))|\(text[index..<end])")
                index = end
            }
        }
    }

    func testTour() async throws {
        let moon = try XCTUnwrap(model.series(id: "web-demo-moon"))
        let solo = try XCTUnwrap(model.series(id: "web-demo-solo"))

        // No categories of your own, and a library that fills up after it's on screen: every type keeps its
        // tab, and no count may be cut to "…".
        let demo = model.state
        let library: LibraryModel = model
        let more = (1...124).map { n in
            MangaSeries(id: "web-demo-more\(n)", url: URL(string: "https://example.invalid/more\(n)")!, title: "Series \(n)",
                        cover: URL(string: "https://example.invalid/cover/more\(n)")!, kind: .web, chapters: Array(moon.chapters.suffix(3)), added: Date())
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            library.state.series = (demo.series ?? []) + more
        }
        UserDefaults.standard.set(false, forKey: "libraryShowQuote")
        try await show("library tabs", wait: 9, RootView())
        UserDefaults.standard.removeObject(forKey: "libraryShowQuote")
        model.state = demo
        model.addCategory("Weekend reads")
        if let shelf = model.categories.last { model.set(Array(model.librarySeries.prefix(5)), in: shelf, true) }
        try await show("library", wait: 9, RootView())
        // Without the launch card, so the grid is right at the top.
        UserDefaults.standard.set(false, forKey: "libraryShowQuote")
        try await show("library plain", wait: 5, RootView())
        try await show("series manga", wait: 6, NavigationStack { SeriesView(seriesID: moon.id, reader: .constant(nil)) })
        try await show("series manhwa", wait: 6, NavigationStack { SeriesView(seriesID: solo.id, reader: .constant(nil)) })
        // An iPad-sized page, shown at half size.
        try await show("series wide", wait: 6, NavigationStack { SeriesView(seriesID: moon.id, reader: .constant(nil)) }
            .frame(width: 932, height: 1300).scaleEffect(0.5).frame(width: 466, height: 650))
        // Marking a whole series read can be taken back, progress and new chapters included.
        let untouched = model.state
        model.markAllRead([solo, moon])
        XCTAssertTrue(model.progress(of: solo).finished && model.progress(of: moon).finished)
        XCTAssertEqual(model.newCount(solo), 0)
        model.undoRead()
        XCTAssertEqual(model.state.progress, untouched.progress)
        XCTAssertEqual(Set(model.state.newChapterIDs ?? []), Set(untouched.newChapterIDs ?? []))
        XCTAssertNil(model.readUndo)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            library.markAllRead([moon])
        }
        try await show("series undo", wait: 4, NavigationStack { SeriesView(seriesID: moon.id, reader: .constant(nil)) })
        model.undoRead()
        model.state = untouched
        // A site changed its links: progress, bookmark and place follow, and nothing turns up as new.
        let first = solo.chapters[0], second = solo.chapters[1]
        let firstNow = Chapter(url: URL(string: "https://example.invalid/moved/1")!, title: first.title, number: first.number)
        let secondNow = Chapter(url: URL(string: "https://example.invalid/moved/2")!, title: second.title, number: second.number)
        model.state.progress[first.id] = ChapterProgress(page: 4, pageCount: 9, completed: true)
        model.state.lastChapterID = first.id
        model.state.bookmarks = [Bookmark(seriesID: solo.id, chapterID: first.id, chapterTitle: first.title, page: 4, pageCount: 9)]
        model.state.newChapterIDs = [firstNow.id, second.id]
        model.carry([.init(old: first, new: firstNow), .init(old: second, new: secondNow)])
        XCTAssertEqual(model.state.progress[firstNow.id]?.completed, true)
        XCTAssertNil(model.state.progress[first.id])
        XCTAssertEqual(model.state.lastChapterID, firstNow.id)
        XCTAssertEqual(model.state.bookmarks?.first?.chapterID, firstNow.id)
        XCTAssertEqual(model.state.newChapterIDs, [secondNow.id], "only what was already new stays new")
        model.state = untouched
        // An empty category, and a series without chapters.
        model.addCategory("Empty one")
        let bare = MangaSeries(id: "web-demo-bare", url: URL(string: "https://example.invalid/bare")!, title: "No Chapters Here",
                               cover: URL(string: "https://example.invalid/cover/bare")!, kind: .web, chapters: [], added: Date())
        model.state.series = [bare] + (model.state.series ?? [])
        try await show("library bare series", wait: 6, RootView())
        model.state = untouched
        // A finished series whose first chapter was opened again says so, and doesn't offer chapter 2.
        let before = model.state
        model.markAllRead([solo])
        model.record(solo.chapters[0], page: 0, count: 10)
        XCTAssertTrue(model.progress(of: solo).finished)
        XCTAssertEqual(model.resume(solo)?.id, solo.chapters[0].id)
        try await show("series finished", wait: 5, NavigationStack { SeriesView(seriesID: solo.id, reader: .constant(nil)) })
        model.markUnread(solo)
        XCTAssertEqual(model.readCount(solo), 0)
        model.state = before

        // Reader: mid-chapter, then the last page (the NEXT pill must go away after a few seconds).
        try await show("reader manga", wait: 3, extra: [("clean", 4)], ReaderView(chapter: moon.chapters[20]))
        let last = moon.chapters[22]
        model.state.record(last, page: 17, count: 18)
        try await show("reader last page", wait: 2.5, extra: [("after 6s", 4)], ReaderView(chapter: last))
        try await show("reader manhwa", wait: 3, extra: [("clean", 4)], ReaderView(chapter: solo.chapters[2]))

        try await show("updates", NavigationStack { UpdatesView() })
        try await show("history", NavigationStack { HistoryView() })
        try await show("browse", wait: 3, NavigationStack { BrowseView() })
        try await show("settings", NavigationStack { SettingsView() })
        try await show("settings reader", NavigationStack { ReaderSettingsPage() })
        try await show("settings library", NavigationStack { LibrarySettingsPage() })
        try await show("settings downloads", NavigationStack { DownloadSettingsPage() })
        try await show("settings backup", NavigationStack { BackupSettingsPage() })
        try await show("settings tracking", NavigationStack { TrackingSettingsPage() })
        try await show("settings privacy", NavigationStack { PrivacySettingsPage() })
        try await show("settings categories", NavigationStack { CategoriesPage() })
        try await show("settings about", NavigationStack { AboutPage() })
        try await show("stats", NavigationStack { StatsPage() })
        try await show("sources", NavigationStack { SourcesPage() })
        try await show("guide", NavigationStack { GuideView() })

        try await show("add manga", AddMangaView { _ in })
        try await show("import library", MihonImportSheet())
        try await show("home setup", HomeSetupSheet())
        let withNew = model.state
        model.state.newChapterIDs = []
        try await show("updates empty", UpdatesView())
        model.state = withNew
        try await show("tracking sheet", AniListLinkSheet(series: moon))
        try await show("library options", LibraryOptionsSheet())
        try await show("bookmarks", BookmarksSheet { _ in })
        try await show("search", wait: 3, GlobalSearchSheet(query: "blade"))
    }

    /// A big library must stay cheap on the main thread: what a page turn and a redraw cost there.
    func testBigLibraryStaysQuick() async throws {
        let series = (1...150).map { n in
            MangaSeries(id: "big-\(n)", url: URL(string: "https://example.invalid/big\(n)")!, title: "Series \(n)", kind: .web,
                        chapters: (1...200).map { Chapter(url: URL(string: "https://example.invalid/big\(n)/\($0)")!, title: "Chapter \($0)", number: "\($0)") })
        }
        var state = model.state
        state.series = series
        for one in series.prefix(60) { for chapter in one.chapters.prefix(100) { state.record(chapter, page: 9, count: 10, completed: true) } }
        model.state = state
        let clock = ContinuousClock()
        let encode = try clock.measure { _ = try JSONEncoder().encode(model.state) }
        var page = 0
        let turn = clock.measure { for _ in 0..<10 { page += 1; model.record(series[3].chapters[150], page: page, count: 40) } } / 10
        _ = model.progress(of: series[0])
        let old = clock.measure { for one in series { _ = one.chapters.compactMap { model.state.progress[$0.id]?.updated }.max() } }
        let first = clock.measure { for one in series { _ = model.lastRead(one) } }
        let again = clock.measure { for one in series { _ = model.lastRead(one) } }
        let marking = clock.measure { model.markAllRead(Array(series.prefix(5))) }
        print("CHECK|perf|encode \(encode)|page turn \(turn)|one count pass before \(old), first now \(first), again \(again)|mark 1000 chapters \(marking)")
        XCTAssertLessThan(turn, encode / 2, "Saving must not hold up a page turn")
        XCTAssertLessThan(again, .milliseconds(5))
        StateWriter.flush()
    }
}
