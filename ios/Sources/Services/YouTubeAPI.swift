import Foundation

/// The official YouTube Data API, plus YouTube's public oEmbed endpoint for titles.
struct YouTubeAPI {
    var key: () -> String? = { Keychain.get(.youtubeKey) }
    var send: HTTPSend = Net.live
    private let base = "https://www.googleapis.com/youtube/v3/"

    private struct ErrorBody: Decodable {
        struct Inner: Decodable { struct Item: Decodable { let reason: String? }; let message: String?; let errors: [Item]? }
        let error: Inner
    }

    private func call<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        guard let key = key(), !key.isEmpty else { throw AppError.needsYouTubeKey }
        var q = query
        q["key"] = key
        let (data, http) = try await send(URLRequest(url: Net.url(base + path, q)))
        guard http.statusCode == 200 else { throw Self.error(status: http.statusCode, data: data) }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw AppError.message("YouTube sent a reply Mixdeck couldn’t read.") }
    }

    static func error(status: Int, data: Data) -> AppError {
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        let reason = body?.error.errors?.first?.reason ?? ""
        let message = (body?.error.message ?? "Error \(status)").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        switch reason {
        case "quotaExceeded", "dailyLimitExceeded", "rateLimitExceeded", "userRateLimitExceeded": return .searchLimit
        case "playlistItemsNotAccessible": return .privatePlaylist("YouTube")
        case "playlistNotFound": return .notFound("YouTube")
        case "keyInvalid", "accessNotConfigured", "ipRefererBlocked", "forbidden", "badRequest": return .badYouTubeKey(message)
        default: return status == 429 ? .searchLimit : status == 400 && message.contains("API key") ? .badYouTubeKey(message) : .message("YouTube: \(message)")
        }
    }

    private struct SearchReply: Decodable {
        struct Item: Decodable { struct ID: Decodable { let videoId: String? }; let id: ID; let snippet: Snippet }
        let items: [Item]
    }
    struct Snippet: Decodable { let title: String; let channelTitle: String?; let videoOwnerChannelTitle: String? }
    private struct VideosReply: Decodable {
        struct Item: Decodable {
            struct Details: Decodable { let duration: String? }
            struct Status: Decodable { let embeddable: Bool? }
            let id: String; let snippet: Snippet?; let contentDetails: Details?; let status: Status?
        }
        let items: [Item]
    }

    /// One call from the daily allowance of 100, plus one cheap call for lengths.
    func search(_ text: String, limit: Int = 25) async throws -> [VideoCandidate] {
        let found: SearchReply = try await call("search", ["part": "snippet", "type": "video", "videoEmbeddable": "true", "videoCategoryId": "10", "maxResults": "\(limit)", "q": text])
        let ids = found.items.compactMap(\.id.videoId)
        guard !ids.isEmpty else { return [] }
        let details = (try? await videos(ids)) ?? [:]
        return found.items.compactMap { item in
            guard let id = item.id.videoId else { return nil }
            let length = details[id]?.duration
            if let length, length < 45 { return nil }   // Shorts and teasers
            return VideoCandidate(id: id, title: Self.plain(item.snippet.title), channel: Self.plain(item.snippet.channelTitle ?? ""), duration: length)
        }
    }

    /// Details for up to any number of videos, 50 per call.
    func videos(_ ids: [String]) async throws -> [String: VideoCandidate] {
        var out: [String: VideoCandidate] = [:]
        for start in stride(from: 0, to: ids.count, by: 50) {
            let chunk = ids[start..<min(start + 50, ids.count)]
            let reply: VideosReply = try await call("videos", ["part": "snippet,contentDetails,status", "id": chunk.joined(separator: ",")])
            for v in reply.items where v.status?.embeddable != false {
                out[v.id] = VideoCandidate(id: v.id, title: v.snippet?.title ?? "", channel: v.snippet?.channelTitle ?? "", duration: v.contentDetails?.duration.flatMap(Self.seconds))
            }
        }
        return out
    }

    /// A single video's title without needing a key.
    func title(of id: String) async throws -> VideoCandidate {
        struct Reply: Decodable { let title: String; let author_name: String }
        let (data, http) = try await send(URLRequest(url: Net.url("https://www.youtube.com/oembed", ["format": "json", "url": "https://www.youtube.com/watch?v=\(id)"])))
        guard http.statusCode == 200, let r = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw AppError.message("That video is private, deleted, or can’t be played in other apps.")
        }
        return VideoCandidate(id: id, title: r.title, channel: r.author_name)
    }

    /// A public playlist's name without needing a key. Nil when YouTube won't say.
    func playlistName(_ id: String) async -> String? {
        struct Reply: Decodable { let title: String }
        let url = Net.url("https://www.youtube.com/oembed", ["format": "json", "url": "https://www.youtube.com/playlist?list=\(id)"])
        guard let (data, http) = try? await send(URLRequest(url: url)), http.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.title
    }

    func playlist(_ id: String) async throws -> ImportedPlaylist {
        struct Lists: Decodable { struct Item: Decodable { let snippet: Snippet }; let items: [Item] }
        struct Items: Decodable {
            struct Item: Decodable { struct Details: Decodable { let videoId: String }; let snippet: Snippet; let contentDetails: Details }
            let nextPageToken: String?; let items: [Item]
        }
        var ids: [String] = []
        var page: String?
        repeat {
            var q = ["part": "snippet,contentDetails", "playlistId": id, "maxResults": "50"]
            q["pageToken"] = page
            let reply: Items = try await call("playlistItems", q)
            ids += reply.items.map(\.contentDetails.videoId)
            page = reply.nextPageToken
        } while page != nil && ids.count < 5000
        guard !ids.isEmpty else { throw AppError.emptyPlaylist }
        let name: Lists? = try? await call("playlists", ["part": "snippet", "id": id])
        let details = try await videos(Array(Set(ids)))
        let tracks = ids.compactMap { details[$0] }.map { ImportedTrack(title: $0.title, artist: Self.cleanChannel($0.channel), duration: $0.duration, videoID: $0.id) }
        return ImportedPlaylist(name: name?.items.first?.snippet.title ?? "YouTube playlist", source: "YouTube", tracks: tracks, unavailable: ids.count - tracks.count)
    }

    static func cleanChannel(_ s: String) -> String { s.hasSuffix(" - Topic") ? String(s.dropLast(8)) : s }

    /// Turns "Artist - Song (Official Video)" into its parts for tidy lists.
    static func tidy(title: String, channel: String) -> (title: String, artist: String) {
        var t = title, artist = cleanChannel(channel)
        let extra = #"\s*[\(\[][^\)\]]*\b(official|lyrics?|audio|video|visuali[sz]er|release|hd|hq|4k|mv|m/v)\b[^\)\]]*[\)\]]"#
        t = t.replacingOccurrences(of: extra, with: "", options: [.regularExpression, .caseInsensitive])
        if let bar = t.range(of: " | ") { t = String(t[..<bar.lowerBound]) }
        if !channel.hasSuffix(" - Topic"), let r = t.range(of: " - ") ?? t.range(of: " – ") {
            let left = t[..<r.lowerBound].trimmingCharacters(in: .whitespaces), right = t[r.upperBound...].trimmingCharacters(in: .whitespaces)
            if !left.isEmpty, !right.isEmpty { artist = left; t = right }
        }
        t = t.trimmingCharacters(in: .whitespaces)
        return (t.isEmpty ? title : t, artist.hasSuffix("VEVO") ? String(artist.dropLast(4)) : artist)
    }

    /// "PT1H2M3S" to seconds.
    static func seconds(_ iso: String) -> Double? {
        guard let m = iso.wholeMatch(of: #/P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?/#) else { return nil }
        func n(_ s: Substring?) -> Double { s.flatMap { Double($0) } ?? 0 }
        return n(m.1) * 86400 + n(m.2) * 3600 + n(m.3) * 60 + n(m.4)
    }

    /// The search endpoint returns titles with HTML entities.
    static func plain(_ s: String) -> String {
        [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")].reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
