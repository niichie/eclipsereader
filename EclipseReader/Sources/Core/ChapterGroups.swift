import Foundation

/// Long chapter lists split into runs of 50, so a 200-chapter series isn't one endless scroll.
public enum ChapterGroups {
    public static let size = 50
    /// Shorter lists stay as one plain list.
    public static let smallest = 60

    /// Positions in the chapter list, 50 at a time. A short remainder (under 10) joins the last run.
    public static func ranges(count: Int) -> [Range<Int>] {
        guard count > 0 else { return [] }
        var result: [Range<Int>] = []
        var start = 0
        while start < count {
            var end = min(count, start + size)
            if count - end < 10 { end = count }
            result.append(start..<end)
            start = end
        }
        return result
    }

    /// "Chapters 1 – 50" when both names carry a number, otherwise the two names.
    public static func title(first: String, last: String) -> String {
        if let a = number(first), let b = number(last) { return a == b ? "Chapter \(a)" : "Chapters \(a) – \(b)" }
        return first == last ? first : "\(first) – \(last)"
    }
    /// The number right after "Chapter", "Episode", "Ch." and the like at the start of a name.
    static func number(_ name: String) -> String? {
        guard let match = name.range(of: #"^(?:chapter|episode|ch\.?|ep\.?)\s*\d+(?:\.\d+)?"#, options: [.regularExpression, .caseInsensitive])
        else { return nil }
        let digits = name[match].drop { !$0.isNumber }
        return digits.isEmpty ? nil : String(digits)
    }
}
