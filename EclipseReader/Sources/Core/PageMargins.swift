import Foundation

/// Finds the plain white or black border around a scanned page, so it can be trimmed.
///
/// Nothing drawn may ever be cut: a line of pixels counts as border only when it has no ink on it.
/// (It used to count when 98% of it was blank, but one letter covers well under 2% of a page's
/// height, so the last letters of text set outside the panels were trimmed away as border.)
/// When unsure (dust, a page number, faint tone) the border stays.
public enum PageMargins {
    /// How much to trim from each side, as a fraction of the page's width or height.
    public struct Insets: Equatable, Sendable {
        public var left = 0.0, right = 0.0, top = 0.0, bottom = 0.0
        public init(left: Double = 0, right: Double = 0, top: Double = 0, bottom: Double = 0) {
            self.left = left; self.right = right; self.top = top; self.bottom = bottom
        }
    }
    /// The short side of the small copy to measure. Lettering strokes are still 2 px thick here;
    /// at a much smaller size they fade into the paper.
    public static let shortSide = 700.0
    /// Never more than this from one side.
    static let limit = 0.15

    /// `gray`: one byte per pixel, rows top to bottom. nil when there is nothing to trim.
    public static func find(gray: [UInt8], width: Int, height: Int) -> Insets? {
        guard width > 32, height > 32, gray.count >= width * height else { return nil }
        // Paper left around the art, so text never sits flush against the screen edge.
        let padX = max(1, Int(Double(width) * 0.018)), padY = max(1, Int(Double(height) * 0.012))
        return gray.withUnsafeBufferPointer { pixels in
            /// Blank lines from one edge inward. Pixel `i` of line `n` is at `start + n * step + i * stride`.
            func blankLines(count: Int, length: Int, start: Int, step: Int, stride: Int) -> Int {
                var tones = [Int](repeating: 0, count: 256)
                for i in 0..<length { tones[Int(pixels[start + i * stride])] += 1 }
                var seen = 0, paper = 0
                while paper < 255, seen + tones[paper] <= length / 2 { seen += tones[paper]; paper += 1 }
                guard paper >= 225 || paper <= 30 else { return 0 }
                let faintLimit = max(1, length / 100)
                let most = Int(Double(count) * limit)
                var n = 0
                while n < most {
                    var ink = 0, faint = 0
                    for i in 0..<length {
                        let difference = abs(Int(pixels[start + n * step + i * stride]) - paper)
                        if difference > 40 { ink += 1 } else if difference > 20 { faint += 1 }
                    }
                    // Clear ink stops the trim at once; light grey only when there's a run of it (screentone).
                    if ink > 1 || ink + faint > faintLimit { break }
                    n += 1
                }
                return n
            }
            let left = max(0, blankLines(count: width, length: height, start: 0, step: 1, stride: width) - padX)
            let right = max(0, blankLines(count: width, length: height, start: width - 1, step: -1, stride: width) - padX)
            let top = max(0, blankLines(count: height, length: width, start: 0, step: width, stride: 1) - padY)
            let bottom = max(0, blankLines(count: height, length: width, start: (height - 1) * width, step: -width, stride: 1) - padY)
            guard left + right + top + bottom > 0 else { return nil }
            return Insets(left: Double(left) / Double(width), right: Double(right) / Double(width),
                          top: Double(top) / Double(height), bottom: Double(bottom) / Double(height))
        }
    }
}
