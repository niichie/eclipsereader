import Foundation
import Compression

/// A Mihon / Tachiyomi backup (`.tachibk`, `.proto.gz`). Tachimanga exports the same format
/// ("Tachiyomi-compatible backup"). The file is gzip-compressed protobuf; only the parts this app
/// can use are read: library entries, their chapters (read state and page), categories, trackers
/// and the source names. Extensions and their settings are not part of it, and nothing is run.
public struct MihonBackup: Equatable, Sendable {
    public struct Chapter: Equatable, Sendable {
        public var url = ""
        public var name = ""
        public var scanlator: String?
        public var read = false
        public var bookmark = false
        public var lastPageRead = 0
        public var number: Double = -1
    }
    public struct Tracking: Equatable, Sendable {
        public var syncID = 0
        public var mediaID: Int64 = 0
        public var lastChapterRead: Double = 0
    }
    public struct Manga: Equatable, Sendable {
        public var source: Int64 = 0
        public var url = ""
        public var title = ""
        public var author: String?
        public var summary: String?
        public var cover: String?
        public var chapters: [Chapter] = []
        /// Category `order` values (that is how Mihon links entries to categories).
        public var categories: [Int64] = []
        public var tracking: [Tracking] = []
        public var favorite = true
        /// Chapter address → when it was last read.
        public var history: [String: Date] = [:]
    }
    public struct Category: Equatable, Sendable {
        public var name = ""
        public var order: Int64 = 0
    }
    public var manga: [Manga] = []
    public var categories: [Category] = []
    /// Source id → source name ("MangaDex", "WEBTOON", …).
    public var sources: [Int64: String] = [:]

    /// Mihon's tracker ids.
    public static let myAnimeListID = 1
    public static let aniListID = 2

    public init() {}

    /// Reads a backup file (gzip or already decompressed). Throws for anything else.
    public static func parse(_ file: Data) throws -> MihonBackup {
        let raw = try isGzip(file) ? gunzip(file) : file
        var backup = MihonBackup()
        var reader = ProtoReader(raw)
        while let field = try reader.next() {
            switch (field.number, field.value) {
            case (1, .bytes(let bytes)): backup.manga.append(try manga(bytes))
            case (2, .bytes(let bytes)): backup.categories.append(try category(bytes))
            case (101, .bytes(let bytes)):
                let source = try sourceEntry(bytes)
                if source.id != 0 { backup.sources[source.id] = source.name }
            default: break
            }
        }
        guard !backup.manga.isEmpty || !backup.categories.isEmpty else {
            throw MihonBackupError.notABackup
        }
        return backup
    }

    public static func isGzip(_ data: Data) -> Bool { data.count > 18 && data[data.startIndex] == 0x1f && data[data.startIndex + 1] == 0x8b }

    // MARK: Messages

    private static func manga(_ data: Data) throws -> Manga {
        var item = Manga()
        var reader = ProtoReader(data)
        while let field = try reader.next() {
            switch (field.number, field.value) {
            case (1, .varint(let v)): item.source = Int64(bitPattern: v)
            case (2, .bytes(let b)): item.url = string(b)
            case (3, .bytes(let b)): item.title = string(b)
            case (5, .bytes(let b)): item.author = string(b).nilIfBlank
            case (6, .bytes(let b)): item.summary = string(b).nilIfBlank
            case (9, .bytes(let b)): item.cover = string(b).nilIfBlank
            case (16, .bytes(let b)): item.chapters.append(try chapter(b))
            case (17, .varint(let v)): item.categories.append(Int64(bitPattern: v))
            case (17, .bytes(let b)): item.categories += try packed(b).map { Int64(bitPattern: $0) }
            case (18, .bytes(let b)): item.tracking.append(try tracking(b))
            case (100, .varint(let v)): item.favorite = v != 0
            case (104, .bytes(let b)):
                let entry = try history(b)
                if !entry.url.isEmpty { item.history[entry.url] = entry.date }
            default: break
            }
        }
        return item
    }

    private static func chapter(_ data: Data) throws -> Chapter {
        var item = Chapter()
        var reader = ProtoReader(data)
        while let field = try reader.next() {
            switch (field.number, field.value) {
            case (1, .bytes(let b)): item.url = string(b)
            case (2, .bytes(let b)): item.name = string(b)
            case (3, .bytes(let b)): item.scanlator = string(b).nilIfBlank
            case (4, .varint(let v)): item.read = v != 0
            case (5, .varint(let v)): item.bookmark = v != 0
            case (6, .varint(let v)): item.lastPageRead = Int(clamping: Int64(bitPattern: v))
            case (9, .fixed32(let v)): item.number = Double(Float(bitPattern: v))
            default: break
            }
        }
        return item
    }

    private static func tracking(_ data: Data) throws -> Tracking {
        var item = Tracking()
        var legacy: Int64 = 0
        var reader = ProtoReader(data)
        while let field = try reader.next() {
            switch (field.number, field.value) {
            case (1, .varint(let v)): item.syncID = Int(clamping: v)
            case (3, .varint(let v)): legacy = Int64(bitPattern: v)
            case (6, .fixed32(let v)): item.lastChapterRead = Double(Float(bitPattern: v))
            case (100, .varint(let v)): item.mediaID = Int64(bitPattern: v)
            default: break
            }
        }
        if item.mediaID == 0 { item.mediaID = legacy }
        return item
    }

    private static func category(_ data: Data) throws -> Category {
        var item = Category()
        var reader = ProtoReader(data)
        while let field = try reader.next() {
            switch (field.number, field.value) {
            case (1, .bytes(let b)): item.name = string(b)
            case (2, .varint(let v)): item.order = Int64(bitPattern: v)
            default: break
            }
        }
        return item
    }

    private static func sourceEntry(_ data: Data) throws -> (name: String, id: Int64) {
        var name = "", id: Int64 = 0
        var reader = ProtoReader(data)
        while let field = try reader.next() {
            switch (field.number, field.value) {
            case (1, .bytes(let b)): name = string(b)
            case (2, .varint(let v)): id = Int64(bitPattern: v)
            default: break
            }
        }
        return (name, id)
    }

    private static func history(_ data: Data) throws -> (url: String, date: Date) {
        var url = "", millis: Int64 = 0
        var reader = ProtoReader(data)
        while let field = try reader.next() {
            switch (field.number, field.value) {
            case (1, .bytes(let b)): url = string(b)
            case (2, .varint(let v)): millis = Int64(bitPattern: v)
            default: break
            }
        }
        return (url, Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
    }

    private static func packed(_ data: Data) throws -> [UInt64] {
        var reader = ProtoReader(data)
        var values: [UInt64] = []
        while !reader.atEnd { values.append(try reader.varint()) }
        return values
    }

    private static func string(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    // MARK: Matching to this app's sites

    /// The full address of a backup entry on one of your sites, or nil when its source isn't one of them.
    /// `sites` are (name, address) pairs, for example ("MangaDex", https://mangadex.org/).
    public static func address(of manga: Manga, sourceName: String?, sites: [(name: String, url: URL)]) -> URL? {
        if let absolute = URL(string: manga.url), absolute.scheme == "https", absolute.host != nil { return absolute }
        guard let sourceName, let site = site(named: sourceName, in: sites), let host = site.host else { return nil }
        var path = manga.url.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return nil }
        if !path.hasPrefix("/") { path = "/" + path }
        // Mihon's MangaDex extension stores series as /manga/<id>; the site's own pages are /title/<id>.
        if host.hasSuffix("mangadex.org"), path.hasPrefix("/manga/") { path = "/title/" + path.dropFirst("/manga/".count) }
        return URL(string: "https://\(host)\(path)")
    }

    static func site(named name: String, in sites: [(name: String, url: URL)]) -> URL? {
        let wanted = normalized(name)
        guard wanted.count >= 3 else { return nil }
        if let exact = sites.first(where: { normalized($0.name) == wanted }) { return exact.url }
        // "Webtoons.com" ↔ "WEBTOON", "Weeb Central" ↔ "WeebCentral", or the name is the site's address.
        return sites.first { site in
            let have = normalized(site.name)
            let host = normalized(LinkedSource.root(site.url.host ?? ""))
            return (have.count >= 5 && (wanted.hasPrefix(have) || have.hasPrefix(wanted))) || (!host.isEmpty && (host == wanted || host.hasPrefix(wanted) && wanted.count >= 5))
        }?.url
    }

    static func normalized(_ name: String) -> String {
        var text = name.lowercased()
        // Language tags some extensions add: "Asura Scans (EN)".
        if let open = text.lastIndex(of: "("), text.hasSuffix(")") { text = String(text[..<open]) }
        return text.filter { $0.isLetter || $0.isNumber }
    }

    /// Which of a backup entry's chapters is the same as one of ours: same address (ignoring the host),
    /// then same chapter number.
    public static func matchChapter(_ chapter: Chapter, in chapters: [ReaderCore_Chapter]) -> ReaderCore_Chapter? {
        let path = chapter.url.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        // The last part of an address is only trusted when it's long enough to be an id, not "1".
        let last = path.split(separator: "/").last.map(String.init) ?? ""
        if !path.isEmpty {
            if let hit = chapters.first(where: {
                let ours = $0.url.path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let full = LinkedSource.key($0.url)
                return ours == path || full.hasSuffix("/" + path) || (last.count >= 8 && ours.hasSuffix("/" + last))
            }) { return hit }
        }
        guard chapter.number >= 0 else { return nil }
        return chapters.first { abs((ChapterOrder.number(of: $0) ?? -99) - chapter.number) < 0.001 }
    }
}

public typealias ReaderCore_Chapter = Chapter

public enum MihonBackupError: LocalizedError, Equatable {
    case notABackup, damaged, tooLarge
    public var errorDescription: String? {
        switch self {
        case .notABackup: "That isn't a Mihon, Tachiyomi or Tachimanga backup (.tachibk or .proto.gz)."
        case .damaged: "That backup is damaged and couldn't be read."
        case .tooLarge: "That backup is too large to read here."
        }
    }
}

private extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

// MARK: - Gzip

extension MihonBackup {
    /// Decompresses a gzip file (RFC 1952): header, raw deflate, trailer with the original size.
    static func gunzip(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { throw MihonBackupError.damaged }
        let flags = bytes[3]
        var index = 10
        if flags & 0x04 != 0 {
            guard index + 2 <= bytes.count else { throw MihonBackupError.damaged }
            index += 2 + (Int(bytes[index]) | Int(bytes[index + 1]) << 8)
        }
        if flags & 0x08 != 0 { while index < bytes.count, bytes[index] != 0 { index += 1 }; index += 1 }
        if flags & 0x10 != 0 { while index < bytes.count, bytes[index] != 0 { index += 1 }; index += 1 }
        if flags & 0x02 != 0 { index += 2 }
        guard index < bytes.count - 8 else { throw MihonBackupError.damaged }
        let tail = bytes.count - 4
        let size = Int(bytes[tail]) | Int(bytes[tail + 1]) << 8 | Int(bytes[tail + 2]) << 16 | Int(bytes[tail + 3]) << 24
        // The trailer holds the size modulo 4 GiB; backups are far smaller, so a size this big means damage.
        guard size > 0 else { throw MihonBackupError.damaged }
        guard size <= 512 * 1024 * 1024 else { throw MihonBackupError.tooLarge }
        let deflated = Array(bytes[index..<(bytes.count - 8)])
        var output = [UInt8](repeating: 0, count: size + 1)
        let written = deflated.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                compression_decode_buffer(dst.baseAddress!, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw MihonBackupError.damaged }
        return Data(output.prefix(written))
    }
}

// MARK: - Protobuf

/// Just enough of the protobuf wire format to read a backup: varints, 32/64-bit values and
/// length-delimited fields. Unknown fields are skipped.
struct ProtoReader {
    enum Value: Equatable { case varint(UInt64), fixed64(UInt64), bytes(Data), fixed32(UInt32) }
    struct Field { let number: Int; let value: Value }
    private let data: [UInt8]
    private var index = 0
    init(_ data: Data) { self.data = [UInt8](data) }
    var atEnd: Bool { index >= data.count }

    mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0, shift: UInt64 = 0
        while true {
            guard index < data.count, shift < 64 else { throw MihonBackupError.damaged }
            let byte = data[index]; index += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
    }

    mutating func next() throws -> Field? {
        guard !atEnd else { return nil }
        let key = try varint()
        let number = Int(key >> 3)
        guard number > 0 else { throw MihonBackupError.damaged }
        switch key & 7 {
        case 0: return Field(number: number, value: .varint(try varint()))
        case 1:
            guard index + 8 <= data.count else { throw MihonBackupError.damaged }
            var value: UInt64 = 0
            for i in 0..<8 { value |= UInt64(data[index + i]) << (8 * UInt64(i)) }
            index += 8
            return Field(number: number, value: .fixed64(value))
        case 2:
            let length = try varint()
            guard length <= UInt64(data.count - index) else { throw MihonBackupError.damaged }
            let end = index + Int(length)
            let slice = Data(data[index..<end]); index = end
            return Field(number: number, value: .bytes(slice))
        case 5:
            guard index + 4 <= data.count else { throw MihonBackupError.damaged }
            var value: UInt32 = 0
            for i in 0..<4 { value |= UInt32(data[index + i]) << (8 * UInt32(i)) }
            index += 4
            return Field(number: number, value: .fixed32(value))
        default: throw MihonBackupError.damaged
        }
    }
}
