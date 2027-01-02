import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

/// The user's own YouTube playlists, through Google's official sign-in and the YouTube Data API. Google doesn't allow signing in
/// on a page inside an app, so iOS opens its own sign-in sheet. Mixdeck may only read, and only while the user is signed in.
@MainActor
final class YouTubeAccount: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = YouTubeAccount(clientID: Bundle.main.object(forInfoDictionaryKey: "GoogleClientID") as? String ?? "")
    static let likedID = "LL"

    struct Tokens: Codable, Equatable { var access: String; var refresh: String?; var expires: Date }

    var send: HTTPSend = Net.live
    private let clientID: String
    private let keeps: Bool
    private var tokens: Tokens? { didSet { if keeps { Keychain.save(tokens, as: "youtube") } } }
    private var session: ASWebAuthenticationSession?

    /// The client ID names the app to Google. It isn't a secret: iPhone apps have none.
    /// Tests bring their own tokens, which are not kept.
    init(clientID: String, tokens: Tokens? = nil) {
        self.clientID = clientID
        keeps = tokens == nil
        let saved: Tokens? = tokens == nil ? Keychain.load("youtube") : nil
        self.tokens = tokens ?? saved
        super.init()
    }

    /// False in a build made without a client ID.
    var isOffered: Bool { clientID.hasSuffix(".apps.googleusercontent.com") }
    var isSignedIn: Bool { isOffered && tokens != nil }

    // MARK: Sign-in

    /// Google sends the user back to an address made of the client ID written backwards.
    private var scheme: String { clientID.split(separator: ".").reversed().joined(separator: ".") }

    func signIn() async throws {
        guard isOffered, session == nil else { throw CancellationError() }   // the sheet is already open
        defer { session = nil }
        let verifier = Self.random(64), state = Self.random(24), redirect = scheme + ":/oauth2redirect"
        let url = Net.url("https://accounts.google.com/o/oauth2/v2/auth", [
            "client_id": clientID, "response_type": "code", "redirect_uri": redirect, "state": state,
            "scope": "https://www.googleapis.com/auth/youtube.readonly",
            "code_challenge_method": "S256", "code_challenge": Self.challenge(verifier),
        ])
        let callback: URL = try await withCheckedThrowingContinuation { done in
            let once = Once()   // a continuation must resume exactly once
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { url, error in
                guard once.claim() else { return }
                if let url { done.resume(returning: url) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { done.resume(throwing: CancellationError()) }
                else { done.resume(throwing: AppError.message("Google’s sign-in page didn’t open. Try again.")) }
            }
            s.presentationContextProvider = self
            session = s
            if !s.start(), once.claim() { done.resume(throwing: AppError.message("Google’s sign-in page didn’t open. Try again.")) }
        }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state else { throw AppError.message("The sign-in couldn’t be verified. Try again.") }
        guard let code = items.first(where: { $0.name == "code" })?.value else { throw CancellationError() }   // the user said no
        try await exchange(["grant_type": "authorization_code", "code": code, "redirect_uri": redirect, "code_verifier": verifier])
    }

    /// Also tells Google to forget the permission.
    func signOut() async {
        let token = tokens?.refresh ?? tokens?.access
        tokens = nil
        if let token { _ = try? await send(Self.form("https://oauth2.googleapis.com/revoke", ["token": token])) }
    }

    private func exchange(_ fields: [String: String]) async throws {
        struct Reply: Decodable { let access_token: String; let refresh_token: String?; let expires_in: Double }
        struct Problem: Decodable { let error: String }
        let (data, http) = try await send(Self.form("https://oauth2.googleapis.com/token", fields.merging(["client_id": clientID]) { old, _ in old }))
        guard http.statusCode == 200, let t = try? JSONDecoder().decode(Reply.self, from: data) else {
            // The permission was withdrawn or ran out.
            if (try? JSONDecoder().decode(Problem.self, from: data))?.error == "invalid_grant" { tokens = nil; throw AppError.needsSignIn(.youtube) }
            throw AppError.message("Google didn’t complete the sign-in. Try again in a moment.")
        }
        tokens = Tokens(access: t.access_token, refresh: t.refresh_token ?? tokens?.refresh, expires: Date().addingTimeInterval(t.expires_in - 60))
    }

    private func accessToken(renew: Bool) async throws -> String {
        guard let t = tokens else { throw AppError.needsSignIn(.youtube) }
        if !renew, t.expires > Date() { return t.access }
        guard let refresh = t.refresh else { tokens = nil; throw AppError.needsSignIn(.youtube) }
        try await exchange(["grant_type": "refresh_token", "refresh_token": refresh])
        guard let fresh = tokens else { throw AppError.needsSignIn(.youtube) }
        return fresh.access
    }

    // MARK: Playlists

    private struct Snippet: Decodable {
        struct Picture: Decodable { let url: String }
        let title: String?; let videoOwnerChannelTitle: String?; let thumbnails: [String: Picture]?
    }
    private struct Lists: Decodable {
        struct Item: Decodable { struct Details: Decodable { let itemCount: Int? }; let id: String; let snippet: Snippet; let contentDetails: Details? }
        let nextPageToken: String?; let items: [Item]
    }

    /// Every playlist the user made, with their liked videos first.
    func playlists() async throws -> [FoundList] {
        var found = [FoundList(title: "Liked Videos", detail: "Everything you liked on YouTube", artwork: nil, link: Self.link(Self.likedID))]
        var page: String?
        repeat {
            var query = ["part": "snippet,contentDetails", "mine": "true", "maxResults": "50"]
            query["pageToken"] = page
            let reply: Lists = try await get("playlists", query)
            found += reply.items.map {
                FoundList(title: $0.snippet.title ?? "Playlist", detail: countOfSongs($0.contentDetails?.itemCount ?? 0),
                          artwork: ($0.snippet.thumbnails?["medium"]?.url).flatMap { URL(string: $0) }, link: Self.link($0.id))
            }
            page = reply.nextPageToken
        } while page != nil
        return found
    }

    /// Reads a playlist of any length that the user may see. Fifty songs cost 2 of the 10,000 units Google allows a day.
    func playlist(_ id: String, progress: ImportProgress) async throws -> ImportedPlaylist {
        struct Items: Decodable {
            struct Item: Decodable { struct Details: Decodable { let videoId: String }; let snippet: Snippet; let contentDetails: Details }
            struct Info: Decodable { let totalResults: Int? }
            let nextPageToken: String?; let pageInfo: Info?; let items: [Item]
        }
        struct Videos: Decodable {
            struct Item: Decodable { struct Details: Decodable { let duration: String? }; let id: String; let contentDetails: Details }
            let items: [Item]
        }
        var tracks: [ImportedTrack] = [], read = 0
        var page: String?
        repeat {
            var query = ["part": "snippet,contentDetails", "playlistId": id, "maxResults": "50"]
            query["pageToken"] = page
            let reply: Items = try await get("playlistItems", query)
            let ids = Set(reply.items.map(\.contentDetails.videoId)).sorted()
            var lengths: [String: String] = [:]
            if !ids.isEmpty {
                let videos: Videos = try await get("videos", ["part": "contentDetails", "id": ids.joined(separator: ",")])
                for v in videos.items { lengths[v.id] = v.contentDetails.duration ?? "" }
            }
            read += reply.items.count
            // A video YouTube has no details for was deleted or is private.
            tracks += reply.items.compactMap { item in
                guard let length = lengths[item.contentDetails.videoId] else { return nil }
                return ImportedTrack(title: item.snippet.title ?? "", artist: YouTubeAPI.cleanChannel(item.snippet.videoOwnerChannelTitle ?? ""),
                                     duration: Self.seconds(length), videoID: item.contentDetails.videoId)
            }
            progress(read, max(read, reply.pageInfo?.totalResults ?? 0))
            page = reply.nextPageToken
        } while page != nil
        guard !tracks.isEmpty else { throw AppError.emptyPlaylist }
        let name: Lists? = id == Self.likedID ? nil : try? await get("playlists", ["part": "snippet", "id": id])
        return ImportedPlaylist(name: name?.items.first?.snippet.title ?? (id == Self.likedID ? "Liked Videos" : "YouTube playlist"), source: "YouTube",
                                tracks: tracks, unavailable: read - tracks.count)
    }

    private func get<T: Decodable>(_ part: String, _ query: [String: String], renew: Bool = false) async throws -> T {
        var request = URLRequest(url: Net.url("https://www.googleapis.com/youtube/v3/\(part)", query))
        request.setValue("Bearer \(try await accessToken(renew: renew))", forHTTPHeaderField: "Authorization")
        let (data, http) = try await Net.patient(request, with: send)
        switch http.statusCode {
        case 200:
            guard let reply = try? JSONDecoder().decode(T.self, from: data) else { throw AppError.message("YouTube sent a reply Mixdeck couldn’t read.") }
            return reply
        case 401 where !renew: return try await get(part, query, renew: true)
        case 401: tokens = nil; throw AppError.needsSignIn(.youtube)
        case 404: throw AppError.notFound("YouTube")
        case 403:
            let text = String(decoding: data, as: UTF8.self)
            if text.contains("quotaExceeded") { throw AppError.message("Google’s daily limit for reading playlists is used up. It starts again at midnight Pacific time.") }
            if text.contains("accessNotConfigured") { throw AppError.message("The YouTube Data API isn’t turned on in the Google project Mixdeck signs in with.") }
            throw AppError.privatePlaylist("YouTube")
        default: throw AppError.message("YouTube had a problem (\(http.statusCode)). Try again.")
        }
    }

    // MARK: Helpers

    private static func link(_ id: String) -> String { "https://www.youtube.com/playlist?list=\(id)" }

    private static func form(_ address: String, _ fields: [String: String]) -> URLRequest {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
        return request
    }

    /// "PT1H2M3S" to seconds.
    static func seconds(_ iso: String) -> Double? {
        guard iso.first == "P" else { return nil }
        let units: [Character: Double] = ["D": 86_400, "H": 3600, "M": 60, "S": 1]
        var total = 0.0, digits = ""
        for c in iso.dropFirst() where c != "T" {
            if c.isNumber { digits.append(c) } else {
                guard let unit = units[c], let n = Double(digits) else { return nil }
                total += n * unit
                digits = ""
            }
        }
        return total > 0 ? total : nil
    }

    private static func random(_ n: Int) -> String {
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

/// Keeps sign-ins in the iPhone's Keychain, never in files or backups.
enum Keychain {
    private static func item(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "mixdeck", kSecAttrAccount as String: name]
    }

    static func load<T: Decodable>(_ name: String) -> T? {
        var out: CFTypeRef?
        guard SecItemCopyMatching(item(name).merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T?, as name: String) {
        SecItemDelete(item(name) as CFDictionary)
        guard let value, let data = try? JSONEncoder().encode(value) else { return }
        SecItemAdd(item(name).merging([kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
}
