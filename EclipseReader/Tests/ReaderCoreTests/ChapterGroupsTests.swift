import XCTest
@testable import ReaderCore

final class ChapterGroupsTests: XCTestCase {
    func testRunsOfFiftyCoverEveryChapterOnce() {
        XCTAssertEqual(ChapterGroups.ranges(count: 0), [])
        XCTAssertEqual(ChapterGroups.ranges(count: 64), [0..<50, 50..<64])
        XCTAssertEqual(ChapterGroups.ranges(count: 100), [0..<50, 50..<100])
        for count in 1...320 {
            XCTAssertEqual(ChapterGroups.ranges(count: count).flatMap { Array($0) }, Array(0..<count))
        }
    }
    func testAShortRemainderJoinsTheLastRun() {
        XCTAssertEqual(ChapterGroups.ranges(count: 201), [0..<50, 50..<100, 100..<150, 150..<201])
    }
    func testTitles() {
        XCTAssertEqual(ChapterGroups.title(first: "Chapter 1", last: "Chapter 50"), "Chapters 1 – 50")
        XCTAssertEqual(ChapterGroups.title(first: "Ch. 10.5: The Storm", last: "Episode 60"), "Chapters 10.5 – 60")
        XCTAssertEqual(ChapterGroups.title(first: "Prologue", last: "Chapter 49"), "Prologue – Chapter 49")
        XCTAssertEqual(ChapterGroups.title(first: "Days 1", last: "Days 50"), "Days 1 – 50")
        XCTAssertEqual(ChapterGroups.title(first: "Chapter 7", last: "Chapter 7"), "Chapter 7")
    }
}
