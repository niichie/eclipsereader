import XCTest
@testable import ReaderCore

final class PageMarginsTests: XCTestCase {
    private let width = 700, height = 1000
    /// A page of plain paper with rectangles of ink on it (x, y, width, height).
    private func page(paper: UInt8 = 250, ink: UInt8 = 10, _ marks: [(Int, Int, Int, Int)]) -> [UInt8] {
        var gray = [UInt8](repeating: paper, count: width * height)
        for (x, y, w, h) in marks {
            for row in y..<(y + h) { for column in x..<(x + w) { gray[row * width + column] = ink } }
        }
        return gray
    }
    private func find(_ gray: [UInt8]) -> PageMargins.Insets? { PageMargins.find(gray: gray, width: width, height: height) }
    private let art = (70, 80, 560, 840)

    func testBlankBordersAreTrimmedLeavingALittlePaper() throws {
        let insets = try XCTUnwrap(find(page([art])))
        XCTAssertEqual(insets.left, Double(70 - 12) / 700, accuracy: 0.002)
        XCTAssertEqual(insets.right, Double(70 - 12) / 700, accuracy: 0.002)
        XCTAssertEqual(insets.top, Double(80 - 12) / 1000, accuracy: 0.002)
        XCTAssertEqual(insets.bottom, Double(80 - 12) / 1000, accuracy: 0.002)
    }

    /// "BUT HIYUKI" set beside the panels lost its last I: one letter is about 1.4% of the page's height.
    func testOneLetterOutsideThePanelsIsKept() {
        let letter = (690, 600, 3, 14)
        XCTAssertEqual(find(page([art, letter]))?.right ?? 0, 0)
        XCTAssertGreaterThan(find(page([art, letter]))?.left ?? 0, 0.05, "The other sides still trim")
        XCTAssertEqual(find(page([art, (6, 600, 3, 14)]))?.left ?? 0, 0)
        XCTAssertEqual(find(page([art, (300, 5, 3, 14)]))?.top ?? 0, 0)
        XCTAssertEqual(find(page([art, (300, 984, 3, 14)]))?.bottom ?? 0, 0)
    }

    func testWhiteLetteringOnABlackBorderIsKept() {
        XCTAssertGreaterThan(find(page(paper: 5, ink: 245, [art]))?.right ?? 0, 0.05)
        XCTAssertEqual(find(page(paper: 5, ink: 245, [art, (690, 600, 3, 14)]))?.right ?? 0, 0)
    }

    func testFaintToneIsArtNotPaper() {
        var gray = page([art])
        for y in 200..<400 { for x in 660..<700 { gray[y * width + x] = 224 } }
        XCTAssertEqual(find(gray)?.right ?? 0, 0)
    }

    func testPaperGrainAndASingleSpeckStillTrim() {
        var gray = page([art, (695, 500, 1, 1)])
        for i in gray.indices where gray[i] == 250 { gray[i] = UInt8(243 + (i &* 7919) % 13) }
        XCTAssertGreaterThan(find(gray)?.right ?? 0, 0.05)
    }

    func testFullBleedAndGreyEdgesAreLeftAlone() {
        XCTAssertNil(find([UInt8](repeating: 128, count: width * height)))
    }

    func testNeverTrimsMoreThanFifteenPercentASide() throws {
        let insets = try XCTUnwrap(find(page([(340, 480, 20, 40)])))
        XCTAssertLessThanOrEqual(max(insets.left, insets.right, insets.top, insets.bottom), 0.15)
    }
}
