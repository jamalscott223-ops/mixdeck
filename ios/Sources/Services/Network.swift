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

    static func busy(_ status: Int, _ body: Data) -> Bool { [429, 500, 502, 503, 504].contains(status) || isOverQuota(body) }

    /// Deezer answers too many requests with a normal status and an error in the text.
    static func isOverQuota(_ body: Data) -> Bool { body.count < 500 && body.range(of: Data("Quota limit exceeded".utf8)) != nil }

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

}

enum AppError: LocalizedError, Equatable {
    case offline
    case needsSignIn(MusicAccount)
    case privatePlaylist(String)
    case notFound(String)
    case emptyPlaylist
    case unsupported(UnsupportedService)
    case invalidLink
    case message(String)

    var title: String {
        switch self {
        case .offline: "You’re offline"
        case .needsSignIn(let account): "Sign in to \(account.name)"
        case .privatePlaylist: "This playlist is private"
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
        case .needsSignIn(let account): "This playlist is private or was deleted. If it’s yours, sign in on \(account.name)’s own page and Mixdeck can read it."
        case .privatePlaylist(let service): "Ask its owner to make it public in \(service), then try again."
        case .notFound(let service): "It may have been deleted or made private in \(service)."
        case .emptyPlaylist: "There are no songs to import."
        case .unsupported(let s): "\(s.reason) \(s.alternative)"
        case .invalidLink: "Paste a link from YouTube, Spotify, Apple Music, SoundCloud, Musi, Deezer or TIDAL."
        case .message(let text): text
        }
    }
}
