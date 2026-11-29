import XCTest
import Compression
@testable import ReaderCore

/// Builds protobuf messages the way Mihon writes them, to test the reader without a real backup file.
private struct ProtoWriter {
    var bytes: [UInt8] = []
    mutating func varint(_ value: UInt64) {
        var v = value
        repeat { var b = UInt8(v & 0x7f); v >>= 7; if v != 0 { b |= 0x80 }; bytes.append(b) } while v != 0
    }
    mutating func key(_ number: Int, _ type: UInt64) { varint(UInt64(number) << 3 | type) }
    mutating func int(_ number: Int, _ value: Int64) { key(number, 0); varint(UInt64(bitPattern: value)) }
    mutating func bool(_ number: Int, _ value: Bool) { int(number, value ? 1 : 0) }
    mutating func float(_ number: Int, _ value: Float) {
        key(number, 5); let bits = value.bitPattern
        for i in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: bits >> (8 * UInt32(i)))) }
    }
    mutating func data(_ number: Int, _ value: [UInt8]) { key(number, 2); varint(UInt64(value.count)); bytes += value }
    mutating func string(_ number: Int, _ value: String) { data(number, Array(value.utf8)) }
    mutating func message(_ number: Int, _ build: (inout ProtoWriter) -> Void) {
        var inner = ProtoWriter(); build(&inner); data(number, inner.bytes)
    }
}

private func gzip(_ raw: [UInt8]) -> Data {
    var out = [UInt8](repeating: 0, count: raw.count + 1024)
    let n = raw.withUnsafeBufferPointer { src in
        out.withUnsafeMutableBufferPointer { dst in
            compression_encode_buffer(dst.baseAddress!, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_ZLIB)
        }
    }
    var file: [UInt8] = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3]
    file += out.prefix(n)
    file += [0, 0, 0, 0] // CRC (not checked)
    let size = UInt32(raw.count)
    for i in 0..<4 { file.append(UInt8(truncatingIfNeeded: size >> (8 * UInt32(i)))) }
    return Data(file)
}

final class MihonBackupTests: XCTestCase {
    private func sampleBackup() -> [UInt8] {
        var w = ProtoWriter()
        w.message(1) { m in
            m.int(1, 2499283573021220255) // MangaDex's source id
            m.string(2, "/manga/a1c7c817-4e59-43b7-9365-09675a149a6f")
            m.string(3, "One Piece")
            m.string(5, "Oda Eiichiro")
            m.message(16) { c in c.string(1, "/chapter/aaaa"); c.string(2, "Chapter 1"); c.bool(4, true); c.float(9, 1) }
            m.message(16) { c in c.string(1, "/chapter/bbbb"); c.string(2, "Chapter 2"); c.int(6, 7); c.float(9, 2); c.string(3, "TCB") }
            m.int(17, 1)
            m.message(18) { t in t.int(1, 2); t.int(100, 30013); t.float(6, 1) }
            m.message(18) { t in t.int(1, 1); t.int(3, 13) }
            m.message(104) { h in h.string(1, "/chapter/aaaa"); h.int(2, 1_700_000_000_000) }
        }
        w.message(1) { m in
            m.int(1, 777)
            m.string(2, "/series/some-series")
            m.string(3, "Somewhere Else")
            m.bool(100, false)
        }
        w.message(2) { c in c.string(1, "Reading"); c.int(2, 1) }
        w.message(101) { s in s.string(1, "MangaDex"); s.int(2, 2499283573021220255) }
        w.message(101) { s in s.string(1, "Unknown Scans (EN)"); s.int(2, 777) }
        return w.bytes
    }

    func testReadsGzipBackup() throws {
        let backup = try MihonBackup.parse(gzip(sampleBackup()))
        XCTAssertEqual(backup.manga.count, 2)
        let piece = try XCTUnwrap(backup.manga.first)
        XCTAssertEqual(piece.title, "One Piece")
        XCTAssertEqual(piece.author, "Oda Eiichiro")
        XCTAssertEqual(piece.chapters.map(\.read), [true, false])
        XCTAssertEqual(piece.chapters[1].lastPageRead, 7)
        XCTAssertEqual(piece.chapters[1].number, 2)
        XCTAssertEqual(piece.chapters[1].scanlator, "TCB")
        XCTAssertEqual(piece.categories, [1])
        XCTAssertEqual(piece.tracking.first { $0.syncID == MihonBackup.aniListID }?.mediaID, 30013)
        XCTAssertEqual(piece.tracking.first { $0.syncID == MihonBackup.myAnimeListID }?.mediaID, 13, "old backups keep the id in the legacy field")
        XCTAssertEqual(piece.history["/chapter/aaaa"], Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertFalse(backup.manga[1].favorite)
        XCTAssertEqual(backup.categories, [MihonBackup.Category(name: "Reading", order: 1)])
        XCTAssertEqual(backup.sources[2499283573021220255], "MangaDex")
        // Uncompressed files read the same.
        XCTAssertEqual(try MihonBackup.parse(Data(sampleBackup())), backup)
    }

    func testRejectsOtherFiles() {
        XCTAssertThrowsError(try MihonBackup.parse(Data("{\"version\":1}".utf8)))
        var broken = [UInt8](gzip(sampleBackup()))
        broken.removeLast(30)
        broken += [UInt8](repeating: 0, count: 8)
        XCTAssertThrowsError(try MihonBackup.parse(Data(broken)))
        XCTAssertThrowsError(try MihonBackup.parse(Data([0x0a, 0xff, 0xff, 0xff, 0x0f])), "a length past the end is refused")
    }

    func testMatchesEntriesToYourSites() {
        let sites: [(name: String, url: URL)] = [("MangaDex", URL(string: "https://mangadex.org/")!),
                                                 ("WeebCentral", URL(string: "https://weebcentral.com/")!),
                                                 ("WEBTOON", URL(string: "https://www.webtoons.com/en/")!)]
        var manga = MihonBackup.Manga()
        manga.url = "/manga/a1c7c817-4e59-43b7-9365-09675a149a6f"
        XCTAssertEqual(MihonBackup.address(of: manga, sourceName: "MangaDex", sites: sites)?.absoluteString,
                       "https://mangadex.org/title/a1c7c817-4e59-43b7-9365-09675a149a6f")
        manga.url = "/series/01J76XY/one-piece"
        XCTAssertEqual(MihonBackup.address(of: manga, sourceName: "Weeb Central", sites: sites)?.host, "weebcentral.com")
        manga.url = "/en/fantasy/tower-of-god/list?title_no=95"
        XCTAssertEqual(MihonBackup.address(of: manga, sourceName: "Webtoons.com", sites: sites)?.absoluteString,
                       "https://www.webtoons.com/en/fantasy/tower-of-god/list?title_no=95")
        XCTAssertNil(MihonBackup.address(of: manga, sourceName: "Unknown Scans (EN)", sites: sites))
        XCTAssertNil(MihonBackup.address(of: manga, sourceName: nil, sites: sites))
        manga.url = "https://example.org/series/1"
        XCTAssertEqual(MihonBackup.address(of: manga, sourceName: nil, sites: sites)?.host, "example.org", "full addresses are kept")
    }

    func testMatchesChaptersByAddressThenNumber() {
        let ours = [Chapter(url: URL(string: "https://mangadex.org/chapter/aaaa")!, title: "Chapter 1", number: "1"),
                    Chapter(url: URL(string: "https://mangadex.org/chapter/zzzz")!, title: "Chapter 2", number: "2")]
        var first = MihonBackup.Chapter(); first.url = "/chapter/aaaa"; first.number = 9
        XCTAssertEqual(MihonBackup.matchChapter(first, in: ours)?.number, "1", "the address wins over the number")
        var second = MihonBackup.Chapter(); second.url = "/chapter/other"; second.number = 2
        XCTAssertEqual(MihonBackup.matchChapter(second, in: ours)?.number, "2")
        var none = MihonBackup.Chapter(); none.url = "/x"; none.number = 40
        XCTAssertNil(MihonBackup.matchChapter(none, in: ours))
    }
}
