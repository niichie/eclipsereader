import XCTest
@testable import ReaderCore

final class ChapterAddressNameTests: XCTestCase {
    private func chapter(_ id: Int, _ title: String? = nil, number: String? = nil) -> Chapter {
        Chapter(url: URL(string: "https://example.com/manga/118/chapter/\(id)")!, title: title ?? String(id), number: number ?? String(id))
    }

    func testDatabaseNumbersBecomeChapterNumbersInOrder() {
        let list = [31843, 31841, 31842, 31850].map { chapter($0) }
        let out = ChapterOrder.relabelAddressNames(list)
        XCTAssertEqual(out.map(\.title), ["Chapter 1", "Chapter 2", "Chapter 3", "Chapter 4"])
        XCTAssertEqual(out.map(\.number), ["1", "2", "3", "4"])
        XCTAssertEqual(out.map { $0.url.lastPathComponent }, ["31841", "31842", "31843", "31850"])
    }

    func testNewChaptersContinueAfterTheRelabelledOnes() {
        let earlier = ChapterOrder.relabelAddressNames([31841, 31842].map { chapter($0) })
        let out = ChapterOrder.relabelAddressNames(earlier + [chapter(31845), chapter(31844)])
        XCTAssertEqual(out.map(\.title), ["Chapter 1", "Chapter 2", "Chapter 3", "Chapter 4"])
        XCTAssertEqual(out.last?.url.lastPathComponent, "31845")
    }

    func testRealChapterNumbersAreLeftAlone() {
        // Bare numbers that are the chapter number (short), named chapters, and big real numbers with a word.
        let short = [1, 2, 3].map { chapter($0) }
        XCTAssertEqual(ChapterOrder.relabelAddressNames(short), short)
        let named = [chapter(1130, "Chapter 1130"), chapter(1131, "Chapter 1131")]
        XCTAssertEqual(ChapterOrder.relabelAddressNames(named), named)
        // A number that isn't the address's own number is a real name.
        let other = [Chapter(url: URL(string: "https://example.com/read/a")!, title: "2024", number: ""),
                     Chapter(url: URL(string: "https://example.com/read/b")!, title: "2025", number: "")]
        XCTAssertEqual(ChapterOrder.relabelAddressNames(other), other)
        // A real mix (a named prologue) is left as the site wrote it.
        let mixed = [chapter(31840, "Prologue"), chapter(31841), chapter(31842)]
        XCTAssertEqual(ChapterOrder.relabelAddressNames(mixed), mixed)
    }

    func testSeriesPageWithNumberedLinksReadsAsChapters() throws {
        let html = """
        <html><head><title>Solo Leveling</title></head><body><ul>
        <li><a href="/manga/118/chapter/31842">31842</a></li>
        <li><a href="/manga/118/chapter/31841">31841</a></li>
        <li><a href="/manga/118/chapter/31843">31843</a></li>
        </ul></body></html>
        """
        let found = try LinkedSource.analyze(html: html, url: URL(string: "https://example.com/manga/118")!)
        XCTAssertEqual(found.chapters.map(\.title), ["Chapter 1", "Chapter 2", "Chapter 3"])
    }
}
