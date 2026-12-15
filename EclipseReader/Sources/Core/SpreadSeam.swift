import Foundation
import CoreGraphics

/// Finds two-page spreads: the facing edges of the two halves of one picture carry on into each
/// other. Each page is reduced to its two outermost pixel columns; a spread is when one page's
/// edge matches the neighbouring page's opposite edge closely, and both edges have art on them
/// (two blank margins would "match" trivially).
public enum SpreadSeam {
    public struct Edges: Equatable, Sendable {
        /// RGB along the left and right edges, top to bottom (`rows` samples each).
        public var left: [UInt8]
        public var right: [UInt8]
        public init(left: [UInt8], right: [UInt8]) { self.left = left; self.right = right }
    }
    static let rows = 96
    static let columns = 160

    public static func edges(of image: CGImage) -> Edges? {
        guard image.width > 8, image.height > 8 else { return nil }
        let w = columns, h = rows
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var left = [UInt8](), right = [UInt8]()
        left.reserveCapacity(h * 3); right.reserveCapacity(h * 3)
        // CGContext rows run bottom-up; read them top-down.
        for row in (0..<h).reversed() {
            let l = row * w * 4, r = (row * w + w - 1) * 4
            left += [pixels[l], pixels[l + 1], pixels[l + 2]]
            right += [pixels[r], pixels[r + 1], pixels[r + 2]]
        }
        return Edges(left: left, right: right)
    }

    /// How well `a`'s edge continues into `b`'s, or nil when either edge is blank.
    /// Lower is better: mean per-channel difference (0...255).
    static func seam(_ a: [UInt8], _ b: [UInt8]) -> Double? {
        guard a.count == b.count, !a.isEmpty, hasArt(a), hasArt(b) else { return nil }
        var total = 0
        for i in 0..<a.count { total += abs(Int(a[i]) - Int(b[i])) }
        let difference = Double(total) / Double(a.count)
        // Same shape, not just the same average colour: the brightness along the two edges must rise and fall together.
        guard correlation(luma(a), luma(b)) > 0.8 else { return nil }
        return difference
    }

    /// Whether pages `first` and `second` (in reading order) are one picture. nil: no. false: they
    /// join the normal way for the reading direction. true: they join the other way round.
    public static func join(_ first: Edges, _ second: Edges, rightToLeft: Bool) -> Bool? {
        // Right to left: the second page sits on the left, so its right edge meets the first page's left edge.
        let rtl = seam(second.right, first.left)
        let ltr = seam(first.right, second.left)
        let natural = rightToLeft ? rtl : ltr
        let reversed = rightToLeft ? ltr : rtl
        let limit = 24.0
        if let natural, natural < limit, natural <= (reversed ?? .infinity) { return false }
        if let reversed, reversed < limit * 0.8 { return true }
        return nil
    }

    static func luma(_ rgb: [UInt8]) -> [Double] {
        stride(from: 0, to: rgb.count, by: 3).map { 0.3 * Double(rgb[$0]) + 0.59 * Double(rgb[$0 + 1]) + 0.11 * Double(rgb[$0 + 2]) }
    }
    static func hasArt(_ rgb: [UInt8]) -> Bool {
        let values = luma(rgb)
        let mean = values.reduce(0, +) / Double(values.count)
        let spread = sqrt(values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count))
        return spread > 22 && mean < 240
    }
    static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(a.count)
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var cov = 0.0, va = 0.0, vb = 0.0
        for i in 0..<a.count {
            cov += (a[i] - ma) * (b[i] - mb); va += (a[i] - ma) * (a[i] - ma); vb += (b[i] - mb) * (b[i] - mb)
        }
        guard va > 0, vb > 0 else { return 0 }
        return cov / sqrt(va * vb)
    }
}
