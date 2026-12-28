import XCTest
@testable import ReaderCore

final class ChapterRefreshTests: XCTestCase {
    private func list(_ range: ClosedRange<Int>, at base: String, title: (Int) -> String = { "Chapter \($0)" }) -> [Chapter] {
        range.map { Chapter(url: URL(string: "https://\(base)/chapter-\($0)")!, title: title($0), number: "\($0)") }
    }
    func testAFinishedSeriesWhoseLinksChangedHasNothingNew() {
        let old = list(1...201, at: "a.example/solo-leveling-1a2b"), now = list(1...201, at: "a.example/solo-leveling-9f8e")
        let result = ChapterRefresh.compare(old, with: now.reversed())
        XCTAssertTrue(result.fresh.isEmpty)
        XCTAssertEqual(result.kept, now)
        XCTAssertEqual(result.moved.map(\.old), old)
        XCTAssertEqual(result.moved.map(\.new), now)
    }
    func testOnlyTheNextChapterIsNewWhenLinksChange() {
        let result = ChapterRefresh.compare(list(1...50, at: "a.example/x"), with: list(1...51, at: "b.example/y"))
        XCTAssertEqual(result.fresh.map(\.number), ["51"])
        XCTAssertEqual(result.kept.count, 50)
    }
    func testANormalUpdate() {
        let old = list(1...50, at: "a.example/x")
        let result = ChapterRefresh.compare(old, with: list(1...52, at: "a.example/x"))
        XCTAssertEqual(result.kept, old)
        XCTAssertEqual(result.fresh.map(\.number), ["51", "52"])
        XCTAssertTrue(result.moved.isEmpty)
    }
    func testChaptersAddedTwiceByEarlierVersionsComeTogether() {
        let old = list(1...201, at: "a.example/old"), now = list(1...201, at: "a.example/new")
        let result = ChapterRefresh.compare(ChapterOrder.sorted(old + now), with: now)
        XCTAssertEqual(result.kept, now)
        XCTAssertTrue(result.fresh.isEmpty)
        XCTAssertEqual(result.moved.count, 201)
    }
    func testASiteThatListsOnlyItsLatestChaptersLosesNothing() {
        let old = list(1...100, at: "a.example/x")
        let result = ChapterRefresh.compare(old, with: list(60...101, at: "a.example/x"))
        XCTAssertEqual(result.kept, old)
        XCTAssertEqual(result.fresh.map(\.number), ["101"])
        XCTAssertTrue(result.moved.isEmpty)
    }
    func testASecondSeasonIsNew() {
        let old = list(1...20, at: "a.example/s1")
        let result = ChapterRefresh.compare(old, with: list(1...3, at: "a.example/s2", title: { "Season 2 Episode \($0)" }))
        XCTAssertEqual(result.kept, old)
        XCTAssertEqual(result.fresh.count, 3)
    }
    func testDownloadedChaptersStayWhereTheirFilesAre() {
        let old = list(1...3, at: "a.example/old"), now = list(1...3, at: "a.example/new")
        let result = ChapterRefresh.compare(old, with: now, keepsAddress: { $0.number == "2" })
        XCTAssertEqual(result.kept, [now[0], old[1], now[2]])
        XCTAssertTrue(result.fresh.isEmpty)
        XCTAssertEqual(result.moved.map(\.old.number), ["1", "3"])
    }
    func testYourOwnNumbersStay() {
        let old = ChapterOrder.numbered(list(900...902, at: "a.example/old"), from: 1)
        let result = ChapterRefresh.compare(old, with: list(950...952, at: "a.example/new"), numbered: true)
        XCTAssertEqual(result.kept.map(\.title), ["Chapter 1", "Chapter 2", "Chapter 3"])
        XCTAssertEqual(result.kept.map(\.url.lastPathComponent), ["chapter-950", "chapter-951", "chapter-952"])
        XCTAssertTrue(result.fresh.isEmpty)
    }
    func testASeriesAddedWithoutChapters() {
        let now = list(1...30, at: "a.example/x")
        XCTAssertTrue(ChapterRefresh.compare([], with: now).fresh.isEmpty)
        XCTAssertEqual(ChapterRefresh.compare([], with: now).kept, now)
        XCTAssertEqual(ChapterRefresh.compare([], with: Array(now.prefix(1))).fresh.count, 1)
    }
}
