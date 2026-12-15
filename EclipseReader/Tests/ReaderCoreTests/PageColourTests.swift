import XCTest
@testable import ReaderCore

final class PageColourTests: XCTestCase {
    /// Builds counts for a page made of runs of one colour: (r, g, b, share of the page).
    private func page(_ runs: [(Int, Int, Int, Double)], total: Int = 10_000) -> PageColour.Counts {
        var counts = PageColour.Counts()
        var used = 0
        for (r, g, b, share) in runs {
            let n = Int(Double(total) * share)
            for _ in 0..<n { counts.add(r: r, g: g, b: b) }
            used += n
        }
        for _ in used..<total { counts.add(r: 128, g: 128, b: 128) }
        return counts
    }

    func testPlainGreyScanIsBlackAndWhite() {
        XCTAssertTrue(PageColour.isBlackAndWhite(page([(250, 250, 250, 0.6), (20, 20, 20, 0.2)])))
    }

    func testYellowedPaperIsBlackAndWhite() {
        // Cream paper (chroma ~28, warm) over most of the page, black ink.
        XCTAssertTrue(PageColour.isBlackAndWhite(page([(238, 228, 210, 0.7), (25, 22, 20, 0.15)])))
    }

    func testSoftPinkColourPageKeepsItsColour() {
        // Spy x Family colour spread: all pinks, reds and skin, one warm hue family, but strong.
        let counts = page([(240, 190, 180, 0.5), (230, 150, 140, 0.15), (200, 60, 60, 0.05), (245, 220, 200, 0.1)])
        XCTAssertFalse(PageColour.isBlackAndWhite(counts))
    }

    func testWeakTealWashKeepsItsColour() {
        // The contents page: a pale teal background (chroma ~26) and black type.
        XCTAssertFalse(PageColour.isBlackAndWhite(page([(150, 176, 168, 0.85), (20, 20, 20, 0.1)])))
    }

    func testMutedMultiHueArtKeepsItsColour() {
        // A night scene: weak blues and a little warm light.
        XCTAssertFalse(PageColour.isBlackAndWhite(page([(60, 70, 95, 0.3), (200, 185, 160, 0.05)])))
    }

    func testAFewColouredSpecksDontMakeAScanColour() {
        // JPEG colour noise on a black-and-white page: well under 1% strong pixels, mixed hues.
        XCTAssertTrue(PageColour.isBlackAndWhite(page([(250, 250, 250, 0.6), (200, 120, 120, 0.002), (120, 120, 200, 0.002)])))
    }
}
