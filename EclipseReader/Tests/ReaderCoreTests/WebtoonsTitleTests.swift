import XCTest
@testable import ReaderCore

final class WebtoonsTitleTests: XCTestCase {
    func testReadButtonIsNotTheEpisodeName() {
        XCTAssertEqual(Webtoons.cleanTitle("Read Episode 1"), "Episode 1")
        XCTAssertEqual(Webtoons.cleanTitle("Read First Episode"), "")
        XCTAssertEqual(Webtoons.cleanTitle("Ep. 1 - The Floor of Tests"), "Ep. 1 - The Floor of Tests")
        XCTAssertEqual(Webtoons.cleanTitle("Ready Player"), "Ready Player")
    }
}
