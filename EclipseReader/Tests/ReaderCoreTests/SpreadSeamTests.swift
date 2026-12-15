import XCTest
import CoreGraphics
@testable import ReaderCore

final class SpreadSeamTests: XCTestCase {
    /// A wide "artwork": smooth colour bands that change down the page and across it.
    private func artwork(width: Int, height: Int, seed: Double) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let fy = Double(y) / Double(height), fx = Double(x) / Double(width)
                pixels[i] = UInt8(127 + 120 * sin(fy * 9 + seed + fx * 2))
                pixels[i + 1] = UInt8(127 + 120 * sin(fy * 5 + seed * 2 + fx))
                pixels[i + 2] = UInt8(127 + 120 * cos(fy * 7 + seed * 3))
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
    private func blank(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    func testFindsTheTwoHalvesOfOnePicture() throws {
        let spread = artwork(width: 1600, height: 1200, seed: 1)
        let leftHalf = try XCTUnwrap(spread.cropping(to: CGRect(x: 0, y: 0, width: 800, height: 1200)))
        let rightHalf = try XCTUnwrap(spread.cropping(to: CGRect(x: 800, y: 0, width: 800, height: 1200)))
        let l = try XCTUnwrap(SpreadSeam.edges(of: leftHalf)), r = try XCTUnwrap(SpreadSeam.edges(of: rightHalf))
        // Right to left: the right half is read first.
        XCTAssertEqual(SpreadSeam.join(r, l, rightToLeft: true), false, "joins the normal way")
        XCTAssertEqual(SpreadSeam.join(l, r, rightToLeft: false), false)
        // Read in the other order, the pair only joins flipped.
        XCTAssertEqual(SpreadSeam.join(l, r, rightToLeft: true), true)
    }

    func testUnrelatedOrBlankPagesDontJoin() throws {
        let a = try XCTUnwrap(SpreadSeam.edges(of: artwork(width: 800, height: 1200, seed: 1)))
        let b = try XCTUnwrap(SpreadSeam.edges(of: artwork(width: 800, height: 1200, seed: 4.2)))
        XCTAssertNil(SpreadSeam.join(a, b, rightToLeft: true))
        let white = try XCTUnwrap(SpreadSeam.edges(of: blank(width: 800, height: 1200)))
        XCTAssertNil(SpreadSeam.join(white, white, rightToLeft: true), "two blank margins aren't a spread")
    }

    func testJoinedPagesAreAlwaysPaired() {
        // Usual pairing (0,1)(2,3)(4,5) splits a spread at 1+2; joined keeps it together.
        let plain = ReadingOrder.groups(count: 6, landscape: true, spreads: true, wide: [])
        XCTAssertEqual(plain.map(\.indices), [[0, 1], [2, 3], [4, 5]])
        let joined = ReadingOrder.groups(count: 6, landscape: true, spreads: true, wide: [], joined: [1: false])
        XCTAssertEqual(joined.map(\.indices), [[0], [1, 2], [3, 4], [5]])
        let flipped = ReadingOrder.groups(count: 4, landscape: true, spreads: true, wide: [], joined: [0: true])
        XCTAssertEqual(flipped.first?.flipped, true)
        XCTAssertEqual(flipped.first?.displayOrder(.rightToLeft), [0, 1], "flipped right-to-left pair shows in page order")
        XCTAssertEqual(PageGroup(indices: [0, 1]).displayOrder(.rightToLeft), [1, 0])
        // Portrait: nothing pairs.
        XCTAssertEqual(ReadingOrder.groups(count: 3, landscape: false, spreads: true, wide: [], joined: [0: false]).map(\.indices), [[0], [1], [2]])
    }
}
