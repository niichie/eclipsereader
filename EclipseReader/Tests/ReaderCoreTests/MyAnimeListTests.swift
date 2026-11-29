import XCTest
@testable import ReaderCore

final class MyAnimeListTests: XCTestCase {
    func testSignInLinkUsesPlainPKCEAndChecksState() throws {
        XCTAssertNil(MyAnimeListAPI.authorizeURL(clientID: "not a client", verifier: "v", state: "s"))
        let verifier = MyAnimeListAPI.makeVerifier()
        XCTAssertGreaterThanOrEqual(verifier.count, 43)
        XCTAssertLessThanOrEqual(verifier.count, 128)
        let url = try XCTUnwrap(MyAnimeListAPI.authorizeURL(clientID: " 0123456789abcdef0123456789abcdef ", verifier: verifier, state: "abc"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "code_challenge" }?.value, verifier)
        XCTAssertEqual(items.first { $0.name == "code_challenge_method" }?.value, "plain")
        XCTAssertEqual(items.first { $0.name == "client_id" }?.value, "0123456789abcdef0123456789abcdef")
        XCTAssertEqual(items.first { $0.name == "redirect_uri" }?.value, "eclipsereader://myanimelist")

        let back = URL(string: "eclipsereader://myanimelist?code=def502&state=abc")!
        XCTAssertEqual(MyAnimeListAPI.code(fromCallback: back, state: "abc"), "def502")
        XCTAssertNil(MyAnimeListAPI.code(fromCallback: back, state: "other"), "a callback from another sign-in is refused")
        XCTAssertEqual(MyAnimeListAPI.callbackError(URL(string: "eclipsereader://myanimelist?error=access_denied&state=abc")!), "access_denied")
    }

    func testTokenRequestsAndReplies() throws {
        let body = String(decoding: MyAnimeListAPI.tokenRequestBody(clientID: "id", code: "a+b", verifier: "v~"), as: UTF8.self)
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("code=a%2Bb"))
        XCTAssertTrue(body.contains("code_verifier=v~"))
        XCTAssertTrue(body.contains("redirect_uri=eclipsereader%3A%2F%2Fmyanimelist"))
        XCTAssertFalse(body.contains("client_secret"), "MAL 'other' clients have no secret, and the app never asks for one")

        let now = Date(timeIntervalSince1970: 1_000)
        let token = try MyAnimeListAPI.parseToken(Data(#"{"token_type":"Bearer","expires_in":2678400,"access_token":"eyA","refresh_token":"def"}"#.utf8), now: now)
        XCTAssertEqual(token, MyAnimeListToken(access: "eyA", refresh: "def", expires: now.addingTimeInterval(2_678_400)))
        XCTAssertFalse(token.needsRefresh(now: now))
        XCTAssertTrue(token.needsRefresh(now: now.addingTimeInterval(2_678_300)))
        XCTAssertThrowsError(try MyAnimeListAPI.parseToken(Data(#"{"error":"invalid_client","message":""}"#.utf8))) { error in
            XCTAssertEqual((error as? MyAnimeListError)?.errorDescription?.contains("client ID"), true)
        }
    }

    func testParsesSearchEntriesAndUser() throws {
        XCTAssertNil(MyAnimeListAPI.searchURL("ab"), "MAL needs at least three characters")
        let long = String(repeating: "x", count: 90)
        let url = try XCTUnwrap(MyAnimeListAPI.searchURL(long))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value?.count, 64)

        let search = #"{"data":[{"node":{"id":2,"title":"Berserk","main_picture":{"medium":"https://cdn.myanimelist.net/b.jpg"},"alternative_titles":{"en":"","ja":"ベルセルク"},"num_chapters":0,"media_type":"manga","start_date":"1989-08-25"}},{"node":{"id":13,"title":"One Piece","alternative_titles":{"en":"One Piece"},"num_chapters":0}}]}"#
        let found = try MyAnimeListAPI.parseSearch(Data(search.utf8))
        XCTAssertEqual(found.map(\.id), [2, 13])
        XCTAssertEqual(found.first?.title, "Berserk", "an empty English title falls back to the main title")
        XCTAssertNil(found.first?.chapters, "0 chapters means still running")
        XCTAssertEqual(found.first?.year, 1989)

        let entry = #"{"id":2,"num_chapters":380,"my_list_status":{"status":"reading","num_chapters_read":372,"is_rereading":false}}"#
        let parsed = try MyAnimeListAPI.parseEntry(Data(entry.utf8))
        XCTAssertEqual(parsed.entry, AniListEntry(progress: 372, status: "reading"))
        XCTAssertEqual(parsed.chapters, 380)
        XCTAssertNil(try MyAnimeListAPI.parseEntry(Data(#"{"id":2,"num_chapters":0}"#.utf8)).entry)
        XCTAssertEqual(try MyAnimeListAPI.parseUser(Data(#"{"id":1,"name":"reader"}"#.utf8)), "reader")
        XCTAssertThrowsError(try MyAnimeListAPI.parseUser(Data(#"{"error":"invalid_token"}"#.utf8)))
    }

    func testOnlyMovesProgressForward() {
        XCTAssertNil(MyAnimeListAPI.update(after: 10, current: AniListEntry(progress: 12, status: "reading"), total: nil))
        XCTAssertEqual(MyAnimeListAPI.update(after: 13, current: AniListEntry(progress: 12, status: "plan_to_read"), total: nil),
                       ["num_chapters_read": "13", "status": "reading"])
        XCTAssertEqual(MyAnimeListAPI.update(after: 40, current: nil, total: 40), ["num_chapters_read": "40", "status": "completed"])
        XCTAssertEqual(MyAnimeListAPI.update(after: 5, current: AniListEntry(progress: 2, status: "rereading"), total: 40),
                       ["num_chapters_read": "5"], "a re-read keeps its status")
    }
}
