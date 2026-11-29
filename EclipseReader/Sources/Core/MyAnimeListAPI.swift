import Foundation

/// A MyAnimeList sign-in: the access token, the token that renews it, and when the access token runs out.
public struct MyAnimeListToken: Codable, Equatable, Sendable {
    public var access: String
    public var refresh: String?
    public var expires: Date?
    public init(access: String, refresh: String?, expires: Date?) {
        self.access = access; self.refresh = refresh; self.expires = expires
    }
    /// Renew a few minutes early so a request never goes out with a token that dies on the way.
    public func needsRefresh(now: Date = Date()) -> Bool {
        guard let expires else { return false }
        return expires.timeIntervalSince(now) < 300
    }
}

/// MyAnimeList's official API (v2): sign-in with PKCE on MAL's own page, search, and list updates.
/// The app sends the requests; everything here is request building and reply parsing.
public enum MyAnimeListAPI {
    public static let redirect = "eclipsereader://myanimelist"
    public static let api = URL(string: "https://api.myanimelist.net/v2/")!
    public static let tokenURL = URL(string: "https://myanimelist.net/v1/oauth2/token")!

    /// A fresh PKCE code verifier (MAL accepts only the "plain" method, so this is also the challenge).
    public static func makeVerifier() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<96).map { _ in alphabet.randomElement()! })
    }

    /// MAL client IDs are 32 hexadecimal characters.
    public static func validClientID(_ raw: String) -> String? {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.count >= 16, id.count <= 64, id.allSatisfy({ $0.isHexDigit }) else { return nil }
        return id
    }

    public static func authorizeURL(clientID: String, verifier: String, state: String) -> URL? {
        guard let id = validClientID(clientID) else { return nil }
        var parts = URLComponents(string: "https://myanimelist.net/v1/oauth2/authorize")!
        parts.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: id),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "code_challenge", value: verifier),
            URLQueryItem(name: "code_challenge_method", value: "plain"),
        ]
        return parts.url
    }

    /// The authorization code from eclipsereader://myanimelist?code=…&state=…, if the state matches.
    public static func code(fromCallback url: URL, state: String) -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else { return nil }
        return code
    }

    /// What MAL said went wrong in the callback (for example access_denied), if anything.
    public static func callbackError(_ url: URL) -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let error = items.first(where: { $0.name == "error" })?.value else { return nil }
        return items.first(where: { $0.name == "message" || $0.name == "hint" })?.value ?? error
    }

    public static func tokenRequestBody(clientID: String, code: String, verifier: String) -> Data {
        form(["client_id": clientID, "grant_type": "authorization_code", "code": code,
              "redirect_uri": redirect, "code_verifier": verifier])
    }
    public static func refreshRequestBody(clientID: String, refresh: String) -> Data {
        form(["client_id": clientID, "grant_type": "refresh_token", "refresh_token": refresh])
    }

    public static func parseToken(_ data: Data, now: Date = Date()) throws -> MyAnimeListToken {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MyAnimeListError.unreadable }
        if let message = errorMessage(object) { throw MyAnimeListError.service(message) }
        guard let access = object["access_token"] as? String, !access.isEmpty else { throw MyAnimeListError.unreadable }
        let seconds = (object["expires_in"] as? Double) ?? (object["expires_in"] as? Int).map(Double.init)
        return MyAnimeListToken(access: access, refresh: object["refresh_token"] as? String,
                                expires: seconds.map { now.addingTimeInterval($0) })
    }

    public static let userURL = URL(string: "https://api.myanimelist.net/v2/users/@me")!
    public static func parseUser(_ data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MyAnimeListError.unreadable }
        if let message = errorMessage(object) { throw MyAnimeListError.service(message) }
        guard let name = object["name"] as? String else { throw MyAnimeListError.unreadable }
        return name
    }

    /// MAL wants 3 to 64 characters in a search.
    public static func searchURL(_ title: String) -> URL? {
        var query = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.count > 64 { query = String(query.prefix(64)) }
        guard query.count >= 3 else { return nil }
        var parts = URLComponents(url: api.appendingPathComponent("manga"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "12"),
                            URLQueryItem(name: "fields", value: "num_chapters,media_type,start_date,main_picture,alternative_titles"),
                            URLQueryItem(name: "nsfw", value: "true")]
        return parts.url
    }

    public static func parseSearch(_ data: Data) throws -> [AniListMedia] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MyAnimeListError.unreadable }
        if let message = errorMessage(object) { throw MyAnimeListError.service(message) }
        let list = object["data"] as? [[String: Any]] ?? []
        return list.compactMap { item -> AniListMedia? in
            guard let node = item["node"] as? [String: Any], let id = node["id"] as? Int else { return nil }
            let english = ((node["alternative_titles"] as? [String: Any])?["en"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let title = TextEntities.decode(english ?? (node["title"] as? String) ?? "Untitled")
            let picture = node["main_picture"] as? [String: Any]
            let cover = ((picture?["medium"] ?? picture?["large"]) as? String).flatMap(URL.init(string:))
            let chapters = (node["num_chapters"] as? Int).flatMap { $0 > 0 ? $0 : nil }
            let year = (node["start_date"] as? String).flatMap { Int($0.prefix(4)) }
            return AniListMedia(id: id, title: title, cover: cover, chapters: chapters,
                                format: node["media_type"] as? String, year: year)
        }
    }

    public static func entryURL(_ id: Int) -> URL {
        var parts = URLComponents(url: api.appendingPathComponent("manga/\(id)"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "fields", value: "num_chapters,my_list_status")]
        return parts.url!
    }

    /// Your entry (nil if it isn't on your list yet) and the manga's chapter count (nil while it's still running).
    public static func parseEntry(_ data: Data) throws -> (entry: AniListEntry?, chapters: Int?) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MyAnimeListError.unreadable }
        if let message = errorMessage(object) { throw MyAnimeListError.service(message) }
        let chapters = (object["num_chapters"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        guard let status = object["my_list_status"] as? [String: Any] else { return (nil, chapters) }
        let rereading = status["is_rereading"] as? Bool == true
        return (AniListEntry(progress: status["num_chapters_read"] as? Int ?? 0,
                             status: rereading ? "rereading" : status["status"] as? String), chapters)
    }

    public static func updateURL(_ id: Int) -> URL { api.appendingPathComponent("manga/\(id)/my_list_status") }

    /// What to send after finishing a chapter, or nil when MAL already has as much (or more).
    /// Progress only moves forward; re-reads stay re-reads.
    public static func update(after progress: Int, current: AniListEntry?, total: Int?) -> [String: String]? {
        if let current, current.progress >= progress { return nil }
        if let total, progress >= total {
            if current?.status == "rereading" { return ["num_chapters_read": String(total), "is_rereading": "false", "status": "completed"] }
            return ["num_chapters_read": String(total), "status": "completed"]
        }
        if current?.status == "rereading" { return ["num_chapters_read": String(progress)] }
        return ["num_chapters_read": String(progress), "status": "reading"]
    }

    public static func form(_ values: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return values.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&").data(using: .utf8)!
    }

    private static func errorMessage(_ object: [String: Any]) -> String? {
        guard let error = object["error"] as? String else { return nil }
        if error == "invalid_token" { return "MyAnimeList signed you out. Sign in again in Settings › Tracking." }
        if error == "invalid_client" { return "MyAnimeList didn't accept that client ID. Check it in your MAL API settings." }
        return (object["message"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (object["hint"] as? String) ?? error
    }
}

public enum MyAnimeListError: LocalizedError, Equatable {
    case notSignedIn, unreadable, service(String)
    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "Sign in to MyAnimeList in Settings › Tracking first."
        case .unreadable: "MyAnimeList sent a reply eclipsereader couldn't read."
        case .service(let message): message
        }
    }
}
