import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// Reads playlists through Spotify's official API, using sign-in with PKCE so there is no secret to store.
@MainActor
final class Spotify: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let redirect = "mixdeck-login://callback"

    struct Tokens: Codable { var access: String; var refresh: String?; var expires: Date }
    private struct TokenReply: Decodable { let access_token: String; let refresh_token: String?; let expires_in: Double }
    private struct TokenError: Decodable { let error: String?; let error_description: String? }

    var send: HTTPSend = Net.live
    private var session: ASWebAuthenticationSession?

    var clientID: String? { Keychain.get(.spotifyClientID) }
    var isSignedIn: Bool { tokens != nil }
    private var tokens: Tokens? {
        get { Keychain.get(.spotifyTokens).flatMap { try? JSONDecoder().decode(Tokens.self, from: Data($0.utf8)) } }
        set { Keychain.set(newValue.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }, for: .spotifyTokens) }
    }
    func signOut() { tokens = nil }

    // MARK: Sign-in

    func signIn() async throws {
        guard let clientID, !clientID.isEmpty else { throw AppError.needsSpotifySetup }
        guard session == nil else { throw CancellationError() }   // the sign-in page is already open
        defer { session = nil }
        let verifier = Self.random(64), state = Self.random(24)
        let url = Net.url("https://accounts.spotify.com/authorize", [
            "client_id": clientID, "response_type": "code", "redirect_uri": Self.redirect, "state": state,
            "scope": "playlist-read-private playlist-read-collaborative",
            "code_challenge_method": "S256", "code_challenge": Self.challenge(verifier),
        ])
        let callback: URL = try await withCheckedThrowingContinuation { done in
            let once = Once()   // a continuation must resume exactly once
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: "mixdeck-login") { url, error in
                guard once.claim() else { return }
                if let url { done.resume(returning: url) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { done.resume(throwing: CancellationError()) }
                else { done.resume(throwing: AppError.message("Spotify sign-in didn’t open. Try again.")) }
            }
            s.presentationContextProvider = self
            session = s
            if !s.start(), once.claim() { done.resume(throwing: AppError.message("Spotify sign-in didn’t open. Try again.")) }
        }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state else { throw AppError.message("Spotify sign-in couldn’t be verified. Try again.") }
        guard let code = items.first(where: { $0.name == "code" })?.value else { throw CancellationError() }
        try await exchange(["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect, "client_id": clientID, "code_verifier": verifier])
    }

    private func exchange(_ fields: [String: String]) async throws {
        var r = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Net.form(fields)
        let (data, http) = try await send(r)
        guard http.statusCode == 200, let t = try? JSONDecoder().decode(TokenReply.self, from: data) else {
            switch (try? JSONDecoder().decode(TokenError.self, from: data))?.error ?? "" {
            case "invalid_grant": tokens = nil; throw AppError.needsSpotifySignIn
            case "invalid_client": throw AppError.spotifyConfig("Spotify didn’t recognise the Client ID. Check it in Settings.")
            default: throw AppError.message("Spotify sign-in failed. Try again in a moment.")
            }
        }
        tokens = Tokens(access: t.access_token, refresh: t.refresh_token ?? tokens?.refresh, expires: Date().addingTimeInterval(t.expires_in - 60))
    }

    private func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let clientID, !clientID.isEmpty else { throw AppError.needsSpotifySetup }
        guard let t = tokens else { throw AppError.needsSpotifySignIn }
        if !forceRefresh, t.expires > Date() { return t.access }
        guard let refresh = t.refresh else { tokens = nil; throw AppError.needsSpotifySignIn }
        try await exchange(["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID])
        guard let fresh = tokens else { throw AppError.needsSpotifySignIn }
        return fresh.access
    }

    // MARK: Playlists

    struct Page: Decodable {
        struct Entry: Decodable { let item: Track? }
        struct Track: Decodable {
            struct Artist: Decodable { let name: String? }
            let name: String?; let duration_ms: Double?; let artists: [Artist]?; let type: String?
        }
        let items: [Entry]; let total: Int?; let next: String?
    }

    static func tracks(_ page: Page) -> [ImportedTrack] {
        page.items.compactMap { entry in
            guard let t = entry.item, t.type != "episode", let name = t.name, !name.isEmpty else { return nil }
            return ImportedTrack(title: name, artist: (t.artists ?? []).compactMap(\.name).joined(separator: ", "), duration: t.duration_ms.map { $0 / 1000 })
        }
    }

    /// Spotify marks a used-up allowance with a reason. Only a short rate limit is worth waiting for.
    private nonisolated static func isBusy(_ status: Int, _ body: Data) -> Bool {
        Net.busy(status, body) && !String(decoding: body, as: UTF8.self).contains("QUOTA_EXCEEDED")
    }

    private func get<T: Decodable>(_ url: URL, retried: Bool = false) async throws -> T {
        var r = URLRequest(url: url)
        r.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        let (data, http) = try await Net.patient(r, with: send, isBusy: Self.isBusy)
        switch http.statusCode {
        case 200:
            guard let v = try? JSONDecoder().decode(T.self, from: data) else { throw AppError.message("Spotify sent a reply Mixdeck couldn’t read.") }
            return v
        case 401 where !retried:
            _ = try await accessToken(forceRefresh: true)
            return try await get(url, retried: true)
        case 401: signOut(); throw AppError.needsSpotifySignIn
        case 403: throw AppError.spotifyConfig("Spotify refused this account. The Client ID’s owner needs Premium, and your account must be on its user list in the Spotify dashboard.")
        case 404: throw AppError.notFound("Spotify")
        case 429:
            let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0) } ?? 60
            throw AppError.message("Spotify is limiting requests. Try again in about \(spokenLength(max(60, wait))).")
        default: throw AppError.message("Spotify had a problem (\(http.statusCode)). Try again.")
        }
    }

    func playlist(_ id: String, progress: ImportProgress = { _, _ in }) async throws -> ImportedPlaylist {
        struct Info: Decodable { struct Owner: Decodable { let id: String? }; let name: String; let owner: Owner? }
        let root = "https://api.spotify.com/v1/playlists/\(id)"
        let info: Info = try await get(Net.url(root, ["fields": "name,owner(id)"]))
        var tracks: [ImportedTrack] = []
        var offset = 0, total = 0
        while true {
            let page: Page
            do {
                page = try await get(Net.url(root + "/items", ["limit": "100", "offset": "\(offset)"]))
            } catch AppError.notFound(_) {
                // The playlist itself opened, so its songs are what is blocked.
                throw info.owner?.id == "spotify" ? AppError.editorialPlaylist : AppError.privatePlaylist("Spotify")
            } catch AppError.spotifyConfig(_) {
                // The account was good enough to open the playlist, so this one is off limits.
                throw AppError.message("Spotify won’t share the songs in this playlist. In Spotify, add them to a playlist of your own and import that.")
            }
            total = page.total ?? total
            tracks += Self.tracks(page)
            offset += 100
            progress(min(offset, total), total)
            if page.next == nil || page.items.isEmpty { break }
        }
        guard !tracks.isEmpty else { throw AppError.emptyPlaylist }
        return ImportedPlaylist(name: info.name, source: "Spotify", tracks: tracks, unavailable: max(0, total - tracks.count))
    }

    // MARK: Helpers

    static func random(_ n: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<n).map { _ in chars.randomElement()! })   // SystemRandomNumberGenerator is cryptographically secure
    }
    static func challenge(_ verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }
}

/// True the first time it is asked, false after that.
private final class Once {
    private var used = false
    func claim() -> Bool { defer { used = true }; return !used }
}
