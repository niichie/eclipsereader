import Foundation

/// Decides whether a page is black and white (and can be shown as grey) or colour.
///
/// Turning a colour page grey is far worse than leaving a black-and-white scan slightly tinted,
/// so a page only counts as black and white when its colour is weak *and* looks like paper:
/// - Any real colour (strongly coloured pixels on more than 1% of the page) keeps the colour,
///   even when it is all one hue: soft colour art is often all pinks, or a single teal wash
///   (Spy x Family's colour pages were turned grey by the old one-hue rule).
/// - Weak tint counts as aged paper only when it is warm (red through yellow). Paper yellows; it
///   doesn't turn green, blue or purple, so a weak cool tint is a colour page's background.
public enum PageColour {
    /// Hue bins: 0 red-yellow, 1 yellow-green, 2 green-cyan, 3 cyan-blue, 4 blue-magenta, 5 magenta-red.
    public static func hueBin(r: Int, g: Int, b: Int) -> Int {
        let high = max(r, g, b)
        if high == r { return g >= b ? 0 : 5 }
        if high == g { return b >= r ? 2 : 1 }
        return r >= g ? 4 : 3
    }

    /// Counts gathered from a small copy of the page.
    public struct Counts: Equatable, Sendable {
        /// Pixels with a visible tint (chroma above 22 of 255), by hue bin.
        public var tinted = [Int](repeating: 0, count: 6)
        /// Pixels with clear colour (chroma above 40 of 255).
        public var strong = 0
        public var total = 0
        public init() {}

        public mutating func add(r: Int, g: Int, b: Int) {
            total += 1
            let chroma = max(r, g, b) - min(r, g, b)
            guard chroma > 22 else { return }
            tinted[PageColour.hueBin(r: r, g: g, b: b)] += 1
            if chroma > 40 { strong += 1 }
        }
    }

    public static func isBlackAndWhite(_ c: Counts) -> Bool {
        guard c.total > 0 else { return false }
        let total = Double(c.total)
        if Double(c.strong) > total * 0.01 { return false }
        let count = c.tinted.reduce(0, +)
        guard Double(count) >= total * 0.006 else { return true }
        // The tint must be one warm hue family: yellowed or sepia paper.
        let strongest = c.tinted.indices.max { c.tinted[$0] < c.tinted[$1] } ?? 0
        guard strongest == 0 || strongest == 1 || strongest == 5 else { return false }
        let family = c.tinted[strongest] + c.tinted[(strongest + 1) % 6] + c.tinted[(strongest + 5) % 6]
        return Double(family) >= Double(count) * 0.97
    }
}
