import XCTest
@testable import ReaderCore

final class ChapterNumberingTests: XCTestCase {
    func testChaptersAreNumberedInReadingOrderFromTheGivenStart() {
        let list = [31841, 31842, 31845].map {
            Chapter(url: URL(string: "https://example.com/chapter/\($0)?source=user")!, title: String($0), number: String($0))
        }
        let out = ChapterOrder.numbered(list, from: 150)
        XCTAssertEqual(out.map(\.title), ["Chapter 150", "Chapter 151", "Chapter 152"])
        XCTAssertEqual(out.map(\.number), ["150", "151", "152"])
        XCTAssertEqual(out.map(\.id), list.map(\.id), "same chapters, so reading progress stays")
        XCTAssertEqual(ChapterOrder.sorted(out).map(\.title), out.map(\.title), "the numbers keep the order")
    }
}
