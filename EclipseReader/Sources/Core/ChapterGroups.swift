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

    /// "Chapters 1 – 50" when both names start with a word and a number, in the site's own word
    /// ("Days 1 – 50"); otherwise the two names.
    public static func title(first: String, last: String) -> String {
        guard let a = parts(first), let b = parts(last) else { return first == last ? first : "\(first) – \(last)" }
        let usual = ["chapter", "episode", "ch", "ch.", "ep", "ep.", ""]
        let word: String
        if usual.contains(a.word.lowercased()), usual.contains(b.word.lowercased()) { word = a.number == b.number ? "Chapter" : "Chapters" }
        else if a.word.lowercased() == b.word.lowercased() { word = a.word }
        else { return "\(first) – \(last)" }
        return a.number == b.number ? "\(word) \(a.number)" : "\(word) \(a.number) – \(b.number)"
    }
    /// "Days 12: Title" → ("Days", "12").
    static func parts(_ name: String) -> (word: String, number: String)? {
        guard let match = name.range(of: #"^[\p{L}.]*\s*\d+(?:\.\d+)?"#, options: .regularExpression) else { return nil }
        let head = name[match]
        guard let digit = head.firstIndex(where: \.isNumber) else { return nil }
        return (head[..<digit].trimmingCharacters(in: .whitespaces), String(head[digit...]))
    }
}
