import XCTest
@testable import ReaderCore

final class SeriesProgressTests: XCTestCase {
    private let chapters = (1...10).map { Chapter(url: URL(string: "https://example.invalid/\($0)")!, title: "Days \($0)", number: "\($0)") }
    private func progress(_ entries: [(Int, Bool, Double)]) -> [String: ChapterProgress] {
        Dictionary(uniqueKeysWithValues: entries.map { number, done, when in
            (chapters[number - 1].id, ChapterProgress(page: 0, pageCount: 9, completed: done, updated: Date(timeIntervalSince1970: when)))
        })
    }
    private func count(_ entries: [(Int, Bool, Double)]) -> SeriesProgress {
        SeriesProgress(chapters: chapters, progress: progress(entries), new: [chapters[9].id], downloaded: [chapters[0].id, chapters[1].id])
    }

    func testCounts() {
        let result = count([(1, true, 1), (2, true, 2), (3, false, 3)])
        XCTAssertEqual([result.total, result.read, result.new, result.downloaded], [10, 2, 1, 2])
        XCTAssertEqual(result.lastRead, Date(timeIntervalSince1970: 3))
        XCTAssertFalse(result.finished)
    }
    func testCarriesOnWhereYouStopped() {
        XCTAssertEqual(count([]).resume?.number, "1")
        XCTAssertEqual(count([(1, true, 1), (2, false, 2)]).resume?.number, "2")
        XCTAssertEqual(count([(1, true, 1), (2, true, 2)]).resume?.number, "3")
        // Started at chapter 5: carries on from there, then goes back for the ones skipped.
        XCTAssertEqual(count([(5, true, 1)]).resume?.number, "6")
        XCTAssertEqual(count((5...10).map { ($0, true, Double($0)) }).resume?.number, "1")
    }
    /// A finished series said "Continue: Days 2" after its first chapter was opened again.
    func testReopeningAnOldChapterDoesNotSendYouBack() {
        let all = (1...10).map { ($0, true, Double($0)) }
        var again = all; again[0].2 = 99
        XCTAssertTrue(count(again).finished)
        XCTAssertEqual(count(again).resume?.number, "1")
        var partly = Array(all.prefix(7)); partly[0].2 = 99
        XCTAssertEqual(count(partly).resume?.number, "8")
    }
    func testSavesKeepTheNewestState() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("library.json")
        let repository = StateRepository(url: url)
        let writer = StateWriter(repository: repository)
        for i in 0..<50 {
            var state = LibraryState()
            state.lastChapterID = "\(i)"
            writer.save(state) { XCTAssertNil($0) }
        }
        StateWriter.flush()
        XCTAssertEqual(try repository.load().lastChapterID, "49")
    }
}
