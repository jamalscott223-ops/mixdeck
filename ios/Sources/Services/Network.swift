import Foundation
import Security

/// Sends a request. Swapped for a stub in tests.
typealias HTTPSend = (URLRequest) async throws -> (Data, HTTPURLResponse)

enum Net {
    static let live: HTTPSend = { request in
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AppError.message("The server sent an unexpected reply.") }
            return (data, http)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw AppError.message("The server took too long to answer. Try again.")
            default: throw AppError.offline
            }
        }
    }
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 60
        return URLSession(configuration: c)
    }()

    /// Sends a request that only reads, and tries again after a short wait when the server is busy.
    /// Honours Retry-After. A wait too long to sit through is left to the caller, which gets the reply as it is.
    static func patient(_ request: URLRequest, with send: HTTPSend, isBusy: (Int, Data) -> Bool = Net.busy) async throws -> (Data, HTTPURLResponse) {
        for attempt in 0..<3 {
            var asked = 0.0
            do {
                let (data, http) = try await send(request)
                if !isBusy(http.statusCode, data) { return (data, http) }
                asked = http.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0) } ?? 0
                if asked > 20 { return (data, http) }
            } catch is AppError where attempt == 0 {
                // A dropped connection often works the second time.
            }
            let backoff = pow(2.0, Double(attempt)) + Double.random(in: 0..<0.5)
            try await Task.sleep(for: .seconds(max(asked, backoff)))
        }
        return try await send(request)
    }

    static func busy(_ status: Int, _ body: Data) -> Bool { [429, 500, 502, 503, 504].contains(status) }

    /// For services that ask apps to name themselves. Holds nothing about the user.
    static func named(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue("Mixdeck/1.0 (iOS app)", forHTTPHeaderField: "User-Agent")
        return r
    }

    /// For public web pages. The name must not say "iOS": YouTube then answers with its mobile page, which is written differently.
    static func page(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue("Mixdeck/1.0", forHTTPHeaderField: "User-Agent")
        r.setValue("en-US,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        return r
    }

    static func url(_ base: String, _ query: [String: String] = [:]) -> URL {
        var c = URLComponents(string: base)!
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        // URLComponents leaves "+" as is, which servers read as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
    }
}

enum AppError: LocalizedError, Equatable {
    case offline
    case needsYouTubeKey
    case badYouTubeKey(String)
    /// YouTube's free allowance of searches is used up until midnight Pacific time.
    case searchLimit
    case needsSpotifySetup
    case needsSpotifySignIn
    case spotifyConfig(String)
    case privatePlaylist(String)
    case editorialPlaylist
    case notFound(String)
    case emptyPlaylist
    case unsupported(UnsupportedService)
    case invalidLink
    case message(String)

    var title: String {
        switch self {
        case .offline: "You’re offline"
        case .needsYouTubeKey, .badYouTubeKey: "Search needs a YouTube key"
        case .searchLimit: "That’s today’s search limit"
        case .needsSpotifySetup, .spotifyConfig: "Set up Spotify import"
        case .needsSpotifySignIn: "Sign in to Spotify"
        case .privatePlaylist: "This playlist is private"
        case .editorialPlaylist: "Spotify doesn’t share this one"
        case .notFound: "Playlist not found"
        case .emptyPlaylist: "This playlist is empty"
        case .unsupported(let s): s == .notAPlaylist ? "That isn’t a playlist link" : "\(s.name) links can’t be read"
        case .invalidLink: "That link isn’t recognised"
        case .message: "Something went wrong"
        }
    }

    var errorDescription: String? {
        switch self {
        case .offline: "Mixdeck couldn’t connect. Check your internet connection and try again."
        case .needsYouTubeKey: "Add a free YouTube Data API key in Settings to search and to match imported songs."
        case .badYouTubeKey(let why): "YouTube didn’t accept the key: \(why)"
        case .searchLimit: "YouTube allows 100 searches a day for each key. You get more at \(SearchBudget.resetTime). Imports keep their progress."
        case .needsSpotifySetup: "Spotify needs a free Client ID from a Premium account. You only do this once."
        case .needsSpotifySignIn: "Sign in so Spotify lets Mixdeck read the playlist."
        case .spotifyConfig(let why): why
        case .privatePlaylist(let service): "Ask its owner to make it public in \(service), then try again."
        case .editorialPlaylist: "Playlists made by Spotify itself are blocked for other apps. In Spotify, add its songs to a playlist of your own and import that."
        case .notFound(let service): "It may have been deleted or made private in \(service)."
        case .emptyPlaylist: "There are no songs to import."
        case .unsupported(let s): "\(s.reason) \(s.alternative)"
        case .invalidLink: "Paste a link from YouTube, Spotify, Apple Music, SoundCloud, Musi, Deezer or TIDAL."
        case .message(let text): text
        }
    }
}

/// Counts the YouTube searches made on this iPhone today, so an import can say what it will use.
/// YouTube's own count decides. Its day turns at midnight Pacific time.
enum SearchBudget {
    static let daily = 100
    private static let store = UserDefaults.standard
    private static var pacific: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        return c
    }
    private static var today: String {
        let d = pacific.dateComponents([.year, .month, .day], from: Date())
        return "\(d.year ?? 0)-\(d.month ?? 0)-\(d.day ?? 0)"
    }

    private static var used: Int { store.string(forKey: "searchDay") == today ? store.integer(forKey: "searchCount") : 0 }
    static var left: Int { max(0, daily - used) }
    static func use(_ count: Int = 1) { save(used + count) }
    static func useUp() { save(daily) }
    /// A new key starts with its own allowance.
    static func reset() { save(0) }
    private static func save(_ count: Int) {
        store.set(today, forKey: "searchDay")
        store.set(count, forKey: "searchCount")
    }

    /// When the allowance comes back, in the user's own time.
    static var resetTime: String {
        guard let next = pacific.nextDate(after: Date(), matching: DateComponents(hour: 0), matchingPolicy: .nextTime) else { return "midnight Pacific time" }
        return next.formatted(date: .omitted, time: .shortened)
    }
}

/// Small wrapper so keys and tokens live in the iPhone's Keychain, never in files or backups.
enum Keychain {
    enum Item: String { case youtubeKey, spotifyClientID, spotifyTokens }

    static func get(_ item: Item) -> String? {
        var q = query(item)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func set(_ value: String?, for item: Item) -> Bool {
        SecItemDelete(query(item) as CFDictionary)
        guard let value, !value.isEmpty else { return true }
        var q = query(item)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    private static func query(_ item: Item) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "mixdeck", kSecAttrAccount as String: item.rawValue]
    }
}
