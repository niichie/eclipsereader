import Foundation

/// Compares the chapters you have with the list a site gives now.
///
/// A chapter is known by its address, but sites change their addresses (a new domain, a new code in
/// the link, the whole series uploaded again). Those are the chapters you already have, not new ones:
/// they're matched by number, so nothing is announced and reading progress can follow.
public enum ChapterRefresh {
    public struct Move: Equatable, Sendable {
        public let old: Chapter, new: Chapter
        public init(old: Chapter, new: Chapter) { self.old = old; self.new = new }
    }
    public struct Result: Sendable {
        /// The chapters you had, at their current addresses.
        public var kept: [Chapter]
        /// Chapters that really are new.
        public var fresh: [Chapter]
        /// Chapters whose address changed: whatever is stored for `old` belongs to `new` now.
        public var moved: [Move]
    }
    /// - Parameters:
    ///   - numbered: you numbered this series yourself, so its numbers aren't the site's.
    ///   - keepsAddress: chapters that must stay where they are (downloaded ones are filed by address).
    public static func compare(_ have: [Chapter], with found: [Chapter], numbered: Bool = false,
                               keepsAddress: (Chapter) -> Bool = { _ in false }) -> Result {
        let listed = Set(found.map { LinkedSource.key($0.url) })
        let known = Set(have.map { LinkedSource.key($0.url) })
        var seen = known
        let unknown = found.filter { seen.insert(LinkedSource.key($0.url)).inserted }
        // The first chapters of a series added without any aren't news, unless it is only starting.
        guard !have.isEmpty else { return Result(kept: unknown.count > 3 ? unknown : [], fresh: unknown.count > 3 ? [] : unknown, moved: []) }

        /// For each chapter the site no longer lists: the one that took its place.
        var successor: [String: Chapter] = [:], used = Set<String>()
        let gone = have.filter { !listed.contains(LinkedSource.key($0.url)) }
        if numbered {
            // Only a list that moved as a whole can be matched, by position.
            if gone.count == have.count, unknown.count == have.count {
                for (old, new) in zip(have, ChapterOrder.sorted(unknown)) { successor[old.id] = new; used.insert(new.id) }
            }
        } else if !gone.isEmpty {
            // Chapters you already have count too: an earlier version added moved chapters a second time.
            var places: [String: [Chapter]] = [:]
            for chapter in unknown + have.filter({ listed.contains(LinkedSource.key($0.url)) }) {
                if let place = place(chapter) { places[place, default: []].append(chapter) }
            }
            for old in gone {
                guard let place = place(old), let new = places[place]?.first else { continue }
                places[place]?.removeFirst()
                successor[old.id] = new; used.insert(new.id)
            }
        }

        var kept: [Chapter] = [], moved: [Move] = []
        let haveIDs = Set(have.map(\.id))
        for chapter in have where !used.contains(chapter.id) {
            guard let new = successor[chapter.id] else { kept.append(chapter); continue }
            if keepsAddress(chapter) {
                kept.append(chapter)
                if haveIDs.contains(new.id) { moved.append(Move(old: new, new: chapter)) }
            } else {
                kept.append(numbered ? Chapter(url: new.url, title: chapter.title, number: chapter.number, published: chapter.published)
                            : Chapter(url: new.url, title: new.title, number: new.number, published: new.published ?? chapter.published))
                moved.append(Move(old: chapter, new: new))
            }
        }
        return Result(kept: kept, fresh: unknown.filter { !used.contains($0.id) }, moved: moved)
    }
    /// Where a chapter sits in its series: season and number, else its name.
    static func place(_ chapter: Chapter) -> String? {
        if let number = ChapterMerge.key(chapter) { return "\(season(chapter.title))-\(number)" }
        let name = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.isEmpty ? nil : name
    }
    private static let seasonPattern = try? NSRegularExpression(pattern: #"(?i)\b(?:season|s)[\s.]*([0-9]{1,2})\b"#)
    private static func season(_ title: String) -> Int {
        guard let m = seasonPattern?.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let r = Range(m.range(at: 1), in: title) else { return 1 }
        return Int(title[r]) ?? 1
    }
}
