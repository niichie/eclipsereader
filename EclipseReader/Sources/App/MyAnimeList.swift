import SwiftUI
import AuthenticationServices

extension String {
    /// nil for an empty string, so `?? fallback` reads naturally.
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// MyAnimeList tracking: sign in once on MAL's own page (PKCE, with your own MAL client ID), link series,
/// and finished chapters update your MAL list. The sign-in is kept in the iOS Keychain, never in backups.
@MainActor
enum MyAnimeList {
    static let clientKey = "malClientID"
    static let syncKey = "malSync"
    private static let vault = "com.personal.eclipse.reader.myanimelist"
    static var clientID: String { UserDefaults.standard.string(forKey: clientKey) ?? "" }
    static var signedIn: Bool { storedToken() != nil }

    private static func storedToken() -> MyAnimeListToken? {
        TokenVault.read(service: vault).flatMap { try? JSONDecoder().decode(MyAnimeListToken.self, from: Data($0.utf8)) }
    }
    private static func store(_ token: MyAnimeListToken?) {
        let text = token.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        TokenVault.write(text, service: vault)
    }

    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        var request = request
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func tokenRequest(_ body: Data) -> URLRequest {
        var request = URLRequest(url: MyAnimeListAPI.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    /// A working access token, renewed when it is about to run out.
    private static func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let token = storedToken() else { throw MyAnimeListError.notSignedIn }
        guard forceRefresh || token.needsRefresh() else { return token.access }
        guard let refresh = token.refresh, let id = MyAnimeListAPI.validClientID(clientID) else { throw MyAnimeListError.notSignedIn }
        let (data, status) = try await send(tokenRequest(MyAnimeListAPI.refreshRequestBody(clientID: id, refresh: refresh)))
        if status == 400 || status == 401 {
            store(nil)
            throw MyAnimeListError.service("MyAnimeList signed you out. Sign in again in Settings › Tracking.")
        }
        let renewed = try MyAnimeListAPI.parseToken(data)
        store(MyAnimeListToken(access: renewed.access, refresh: renewed.refresh ?? refresh, expires: renewed.expires))
        return renewed.access
    }

    /// An API call with your sign-in; one retry with a renewed token if MAL says the token expired.
    private static func authorized(_ build: () -> URLRequest) async throws -> Data {
        for attempt in 0..<2 {
            var request = build()
            let token = try await accessToken(forceRefresh: attempt == 1)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, status) = try await send(request)
            if status == 401 && attempt == 0 { continue }
            if status == 429 { throw MyAnimeListError.service("MyAnimeList is rate limiting requests. Try again in a minute.") }
            if status == 401 { throw MyAnimeListError.service("MyAnimeList signed you out. Sign in again in Settings › Tracking.") }
            return data
        }
        throw MyAnimeListError.unreadable
    }

    /// Signs in through MyAnimeList's own page and returns your MAL name. The password goes to MAL, never to this app.
    static func signIn(using session: WebAuthenticationSession, model: LibraryModel) async throws -> String {
        guard let id = MyAnimeListAPI.validClientID(clientID) else {
            throw MyAnimeListError.service("Paste your MyAnimeList client ID (32 letters and numbers) first.")
        }
        let verifier = MyAnimeListAPI.makeVerifier()
        let state = UUID().uuidString
        guard let url = MyAnimeListAPI.authorizeURL(clientID: id, verifier: verifier, state: state) else { throw MyAnimeListError.notSignedIn }
        let callback = try await session.authenticate(using: url, callbackURLScheme: AniListAPI.callbackScheme)
        if let problem = MyAnimeListAPI.callbackError(callback) { throw MyAnimeListError.service("MyAnimeList didn't sign you in: \(problem)") }
        guard let code = MyAnimeListAPI.code(fromCallback: callback, state: state) else {
            throw MyAnimeListError.service("MyAnimeList didn't sign you in. Check the app's redirect URL is \(MyAnimeListAPI.redirect).")
        }
        let (data, _) = try await send(tokenRequest(MyAnimeListAPI.tokenRequestBody(clientID: id, code: code, verifier: verifier)))
        store(try MyAnimeListAPI.parseToken(data))
        let name = try MyAnimeListAPI.parseUser(try await authorized { URLRequest(url: MyAnimeListAPI.userURL) })
        model.state.malUser = name
        model.save()
        return name
    }

    static func signOut(model: LibraryModel) {
        store(nil)
        model.state.malUser = nil
        model.save()
    }

    /// Searching works signed in; without a sign-in MAL also accepts the client ID on its own.
    static func search(_ title: String) async throws -> [AniListMedia] {
        guard let url = MyAnimeListAPI.searchURL(title) else {
            throw MyAnimeListError.service("Type at least three letters to search MyAnimeList.")
        }
        if signedIn { return try MyAnimeListAPI.parseSearch(try await authorized { URLRequest(url: url) }) }
        guard let id = MyAnimeListAPI.validClientID(clientID) else { throw MyAnimeListError.notSignedIn }
        var request = URLRequest(url: url)
        request.setValue(id, forHTTPHeaderField: "X-MAL-CLIENT-ID")
        return try MyAnimeListAPI.parseSearch(try await send(request).0)
    }

    static func link(_ series: MangaSeries, to media: AniListMedia?, model: LibraryModel) {
        var links = model.state.malLinks ?? [:]
        links[series.id] = media?.id
        model.state.malLinks = links
        model.save()
    }
    static func linkedID(_ series: MangaSeries, model: LibraryModel) -> Int? { model.state.malLinks?[series.id] }

    /// Pushes the highest chapter you've finished in this series to MAL. Never moves progress backwards.
    static func sync(_ series: MangaSeries, model: LibraryModel) async throws -> Int? {
        guard let id = linkedID(series, model: model) else { return nil }
        let read = series.chapters.filter { model.state.progress[$0.id]?.completed == true }
            .compactMap { AniListAPI.progress(for: $0.number) }.max()
        guard let read else { return nil }
        let current = try MyAnimeListAPI.parseEntry(try await authorized { URLRequest(url: MyAnimeListAPI.entryURL(id)) })
        guard let change = MyAnimeListAPI.update(after: read, current: current.entry, total: current.chapters) else { return current.entry?.progress }
        _ = try await authorized {
            var request = URLRequest(url: MyAnimeListAPI.updateURL(id))
            request.httpMethod = "PATCH"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = MyAnimeListAPI.form(change)
            return request
        }
        return change["num_chapters_read"].flatMap(Int.init)
    }

    /// Called whenever a chapter is finished.
    static func chapterFinished(_ chapter: Chapter, model: LibraryModel) async {
        guard UserDefaults.standard.object(forKey: syncKey) as? Bool ?? true, signedIn,
              model.state.incognito != true,
              let series = model.series(id: model.seriesID(for: chapter)), linkedID(series, model: model) != nil else { return }
        _ = try? await sync(series, model: model)
    }
}

/// Settings › Tracking › MyAnimeList.
struct MyAnimeListSettingsSection: View {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.webAuthenticationSession) private var webAuth
    @AppStorage(MyAnimeList.clientKey) private var clientID = ""
    @AppStorage(MyAnimeList.syncKey) private var sync = true
    @State private var working = false
    @State private var message: String?
    @State private var signedIn = MyAnimeList.signedIn
    var body: some View {
        Section {
            if signedIn, let user = model.state.malUser {
                LabeledContent("Signed in as", value: user)
                Toggle("Update MyAnimeList when I finish a chapter", isOn: $sync)
                Button("Sync every linked series now") { syncAll() }.disabled(working)
                Button("Sign out", role: .destructive) { MyAnimeList.signOut(model: model); signedIn = false }
            } else {
                TextField("MyAnimeList client ID", text: $clientID)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.body.monospaced())
                Button {
                    working = true; message = nil
                    Task {
                        defer { working = false }
                        do {
                            let name = try await MyAnimeList.signIn(using: webAuth, model: model)
                            signedIn = true; message = "Signed in as \(name)."
                        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                        } catch { message = error.localizedDescription }
                    }
                } label: {
                    HStack {
                        Label("Sign in with MyAnimeList", systemImage: "person.crop.circle.badge.checkmark")
                        Spacer()
                        if working { ProgressView() }
                    }
                }
                .disabled(working || MyAnimeListAPI.validClientID(clientID) == nil)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("MyAnimeList")
        } footer: {
            if !signedIn {
                Text("""
                MyAnimeList needs a client of your own (it's free):
                1. On myanimelist.net, open Account Settings › API and create an ID. App type: other.
                2. Set its redirect URL to \(MyAnimeListAPI.redirect)
                3. Paste the Client ID above and sign in. You sign in on MAL's own page; this app never sees your password.
                """)
            } else {
                Text("Linked series: \(model.state.malLinks?.count ?? 0). Progress only ever moves forward, and nothing is sent in incognito.")
            }
        }
    }
    private func syncAll() {
        working = true; message = nil
        Task {
            defer { working = false }
            var done = 0
            for (id, _) in model.state.malLinks ?? [:] {
                guard let series = model.series(id: id) else { continue }
                do { if try await MyAnimeList.sync(series, model: model) != nil { done += 1 } }
                catch { message = error.localizedDescription; return }
            }
            message = "Synced \(done) series."
        }
    }
}
