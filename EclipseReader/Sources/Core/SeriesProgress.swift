import Foundation

/// Everything the library shows about how far you are in a series, counted in one pass over its chapters.
public struct SeriesProgress: Equatable, Sendable {
    public var total = 0
    public var read = 0
    public var new = 0
    public var downloaded = 0
    public var lastRead: Date?
    /// Where to carry on: the chapter you're in the middle of, else the next one you haven't read.
    /// Once everything is read it's the first chapter, to read again.
    public var resume: Chapter?
    public var finished: Bool { total > 0 && read == total }

    public init(chapters: [Chapter], progress: [String: ChapterProgress], new newIDs: Set<String>, downloaded downloadedIDs: Set<String>) {
        total = chapters.count
        var latest: Int?
        var firstUnread: Int?
        for (i, chapter) in chapters.enumerated() {
            let entry = progress[chapter.id]
            if entry?.completed == true { read += 1 } else if firstUnread == nil { firstUnread = i }
            if let updated = entry?.updated, lastRead.map({ updated > $0 }) ?? true { lastRead = updated; latest = i }
            if newIDs.contains(chapter.id) { new += 1 }
            if downloadedIDs.contains(chapter.id) { downloaded += 1 }
        }
        guard let firstUnread else { resume = chapters.first; return }
        func unread(_ i: Int) -> Bool { progress[chapters[i].id]?.completed != true }
        if let latest {
            // The one you're in, or the first unread one after it; reopening an old chapter must not
            // send you back through chapters you've finished.
            resume = chapters[(latest..<chapters.count).first(where: unread) ?? firstUnread]
        } else {
            resume = chapters[firstUnread]
        }
    }
}

/// Writes the library file off the main thread, newest state only, in order.
/// Encoding every chapter of a big library takes long enough to stutter a page turn.
public final class StateWriter: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "EclipseReader.library-file", qos: .utility)
    private let lock = NSLock()
    private var waiting: LibraryState?
    private let repository: StateRepository
    public init(repository: StateRepository) { self.repository = repository }

    /// `done` gets nil, or why it couldn't be saved.
    public func save(_ state: LibraryState, done: @escaping @Sendable (String?) -> Void) {
        lock.withLock { waiting = state }
        Self.queue.async { [self] in
            // A later save already took a newer state along.
            guard let next = lock.withLock({ () -> LibraryState? in defer { waiting = nil }; return waiting }) else { return }
            do { try repository.save(next); done(nil) } catch { done(error.localizedDescription) }
        }
    }
    /// Waits until everything handed over so far is on disk (leaving the app, or reading the file back).
    public static func flush() { queue.sync {} }
}
