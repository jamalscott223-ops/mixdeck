import Foundation

/// Told how far a playlist has been read: songs so far, and songs in total.
typealias ImportProgress = @MainActor (Int, Int) -> Void

/// Remembers recent searches, so asking for the same words again doesn't use up another one.
actor SearchMemory {
    static let shared = SearchMemory()
    private var saved: [String: (videos: [VideoCandidate], date: Date)] = [:]

    func videos(for words: String) -> [VideoCandidate]? {
        guard let old = saved[words], old.date > Date().addingTimeInterval(-6 * 3600) else { return nil }
        return old.videos
    }
    func keep(_ videos: [VideoCandidate], for words: String) {
        if saved.count >= 300 { saved = [:] }
        saved[words] = (videos: videos, date: Date())
    }
}

/// Finds the videos in YouTube's results page, which carries them as JSON inside a script.
enum ResultsPage {
    /// Nil when the page doesn't look as expected. An empty list means YouTube found nothing.
    static func videos(in page: Data) -> [VideoCandidate]? {
        guard let json = json(page) else { return nil }
        var found: [VideoCandidate] = []
        var seen = Set<String>()
        collect("videoRenderer", in: json) { video in
            // Live streams have no length. Anything under 45 seconds is a Short or a teaser.
            guard let id = video["videoId"] as? String, id.count == 11, let title = text(video["title"]),
                  let length = text(video["lengthText"]).flatMap(seconds), length >= 45, seen.insert(id).inserted else { return }
            found.append(VideoCandidate(id: id, title: title, channel: text(video["ownerText"]) ?? text(video["longBylineText"]) ?? "", duration: length))
        }
        return found
    }

    /// The same for a search that asked for playlists.
    static func playlists(in page: Data) -> [FoundList]? {
        guard let json = json(page) else { return nil }
        var found: [FoundList] = []
        collect("lockupViewModel", in: json) { item in
            let link = "https://www.youtube.com/playlist?list=\(item["contentId"] as? String ?? "")"
            let about = PageData.at(item, "metadata", "lockupMetadataViewModel")
            guard case .youtubePlaylist(let id)? = ImportLink.parse(link), !id.hasPrefix("RD"), let title = PageData.at(about, "title", "content") as? String else { return }
            let rows = PageData.at(about, "metadata", "contentMetadataViewModel", "metadataRows") as? [[String: Any]] ?? []
            let owner = (rows.first?["metadataParts"] as? [Any])?.first.flatMap { PageData.at($0, "text", "content") as? String }
            var count: String?, art: String?
            if let image = item["contentImage"] {
                collect("thumbnailBadgeViewModel", in: image) { if count == nil { count = $0["text"] as? String } }
                collect("image", in: image) { if art == nil { art = ($0["sources"] as? [[String: Any]])?.first?["url"] as? String } }
            }
            found.append(FoundList(title: title, detail: Catalog.detail(owner, count), artwork: art.flatMap { URL(string: $0) }, link: link))
        }
        return found
    }

    static func json(_ page: Data) -> Any? { PageData.json(in: page, after: "var ytInitialData = ", before: ";</script>") }

    /// Calls `add` for every object stored under this name, in the order lists give them.
    static func collect(_ name: String, in node: Any, _ add: ([String: Any]) -> Void) {
        if let list = node as? [Any] { for item in list { collect(name, in: item, add) } }
        guard let object = node as? [String: Any] else { return }
        if let match = object[name] as? [String: Any] { return add(match) }
        for value in object.values { collect(name, in: value, add) }
    }

    /// YouTube writes text either whole or in pieces.
    private static func text(_ node: Any?) -> String? {
        guard let node = node as? [String: Any] else { return nil }
        if let whole = node["simpleText"] as? String { return whole }
        guard let runs = node["runs"] as? [[String: Any]] else { return nil }
        return runs.compactMap { $0["text"] as? String }.joined()
    }

    /// "1:02:03" to seconds.
    static func seconds(_ clock: String) -> Double? {
        let parts = clock.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
        guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }
}

/// The official YouTube Data API for people with a key, plus YouTube's public oEmbed endpoint for titles and its results page.
struct YouTubeAPI {
    var key: () -> String? = { Keychain.get(.youtubeKey) }
    var send: HTTPSend = Net.live
    /// Set in the app, where searches are remembered and counted. Tests leave it out.
    var memory: SearchMemory?
    private let base = "https://www.googleapis.com/youtube/v3/"

    private struct ErrorBody: Decodable {
        struct Inner: Decodable { struct Item: Decodable { let reason: String? }; let message: String?; let errors: [Item]? }
        let error: Inner
    }

    private func call<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        guard let key = key(), !key.isEmpty else { throw AppError.needsYouTubeKey }
        var q = query
        q["key"] = key
        let (data, http) = try await Net.patient(URLRequest(url: Net.url(base + path, q)), with: send, isBusy: Self.isBusy)
        guard http.statusCode == 200 else { throw Self.error(status: http.statusCode, data: data) }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw AppError.message("YouTube sent a reply Mixdeck couldn’t read.") }
    }

    /// Only the limit per minute is worth waiting for. The daily one is not.
    private static func isBusy(_ status: Int, _ body: Data) -> Bool {
        if status == 429 || status == 403 { return String(decoding: body, as: UTF8.self).contains("per minute") }
        return Net.busy(status, body)
    }

    static func error(status: Int, data: Data) -> AppError {
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        let reason = body?.error.errors?.first?.reason ?? ""
        let message = (body?.error.message ?? "Error \(status)").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        if message.contains("per minute") { return .message("YouTube is limiting requests. Try again in a minute.") }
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

    /// Searches with the user's key if there is one, and otherwise reads YouTube's public results page.
    func search(_ text: String, limit: Int = 25) async throws -> [VideoCandidate] {
        let words = "\(limit) \(text.lowercased())"
        if let old = await memory?.videos(for: words) { return old }
        guard let key = key(), !key.isEmpty else { return try await publicSearch(text, limit: limit, words: words) }
        do { return try await keyedSearch(text, limit: limit, words: words) }
        catch AppError.searchLimit {
            // The key is used up for today. The page still answers, or the limit is what the user should hear about.
            do { return try await publicSearch(text, limit: limit, words: words) }
            catch is CancellationError { throw CancellationError() }
            catch { throw AppError.searchLimit }
        }
    }

    /// The results page anyone sees without signing in. It isn't an official interface, so YouTube can change it at any time.
    private func publicSearch(_ text: String, limit: Int, words: String) async throws -> [VideoCandidate] {
        let request = Net.page(Net.url("https://www.youtube.com/results", ["search_query": text, "sp": "EgIQAQ=="]))   // videos only
        let (data, http) = try await Net.patient(request, with: send)
        if http.statusCode == 429 { throw AppError.message("YouTube is limiting searches. Try again in a few minutes.") }
        guard http.statusCode == 200, let found = ResultsPage.videos(in: data) else {
            throw AppError.message("YouTube’s results couldn’t be read. Try again, or search on YouTube’s own page.")
        }
        let results = Array(found.prefix(limit))
        if !results.isEmpty { await memory?.keep(results, for: words) }
        try Task.checkCancellation()
        return results
    }

    /// One call from the daily allowance of 100, plus one cheap call for lengths.
    private func keyedSearch(_ text: String, limit: Int, words: String) async throws -> [VideoCandidate] {
        let found: SearchReply
        do {
            found = try await call("search", ["part": "snippet", "type": "video", "videoEmbeddable": "true", "videoCategoryId": "10", "maxResults": "\(limit)", "q": text])
        } catch AppError.searchLimit {
            if memory != nil { SearchBudget.useUp() }
            throw AppError.searchLimit
        }
        if memory != nil { SearchBudget.use() }
        let ids = found.items.compactMap(\.id.videoId)
        guard !ids.isEmpty else { return [] }
        let details = try? await videos(ids)
        let results = found.items.compactMap { item -> VideoCandidate? in
            guard let id = item.id.videoId else { return nil }
            let length = details?[id]?.duration
            if let length, length < 45 { return nil }   // Shorts and teasers
            return VideoCandidate(id: id, title: Self.plain(item.snippet.title), channel: Self.plain(item.snippet.channelTitle ?? ""), duration: length)
        }
        // Without lengths the results are usable but not worth keeping.
        if details != nil { await memory?.keep(results, for: words) }
        try Task.checkCancellation()
        return results
    }

    /// Asks for one video, the cheapest question there is, to see whether the key works.
    func checkKey() async throws {
        let _: VideosReply = try await call("videos", ["part": "id", "id": "jNQXAC9IVRw"])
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

    /// A single video's title without needing a key. Throws when it can't be played here.
    func title(of id: String) async throws -> VideoCandidate {
        guard let video = try await lookUp(id) else { throw AppError.message("That video is private, deleted, or can’t be played in other apps.") }
        return video
    }

    /// Nil when the video is private, deleted or blocked. Throws only when YouTube couldn't be asked.
    func lookUp(_ id: String) async throws -> VideoCandidate? {
        struct Reply: Decodable { let title: String; let author_name: String }
        let url = Net.url("https://www.youtube.com/oembed", ["format": "json", "url": "https://www.youtube.com/watch?v=\(id)"])
        let (data, http) = try await Net.patient(URLRequest(url: url), with: send)
        if http.statusCode == 429 { throw AppError.message("YouTube is limiting requests. Try again in a minute.") }
        guard http.statusCode == 200, let r = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        return VideoCandidate(id: id, title: r.title, channel: r.author_name)
    }

    /// A public playlist's name without needing a key. Nil when YouTube won't say.
    func playlistName(_ id: String) async -> String? {
        struct Reply: Decodable { let title: String }
        let url = Net.url("https://www.youtube.com/oembed", ["format": "json", "url": "https://www.youtube.com/playlist?list=\(id)"])
        guard let (data, http) = try? await send(URLRequest(url: url)), http.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.title
    }

    func playlist(_ id: String, progress: ImportProgress = { _, _ in }) async throws -> ImportedPlaylist {
        struct Lists: Decodable { struct Item: Decodable { let snippet: Snippet }; let items: [Item] }
        struct Items: Decodable {
            struct Item: Decodable { struct Details: Decodable { let videoId: String }; let snippet: Snippet; let contentDetails: Details }
            struct Info: Decodable { let totalResults: Int? }
            let nextPageToken: String?; let pageInfo: Info?; let items: [Item]
        }
        var ids: [String] = []
        var page: String?
        repeat {
            var q = ["part": "snippet,contentDetails", "playlistId": id, "maxResults": "50"]
            q["pageToken"] = page
            let reply: Items = try await call("playlistItems", q)
            ids += reply.items.map(\.contentDetails.videoId)
            page = reply.nextPageToken
            await progress(ids.count, max(ids.count, reply.pageInfo?.totalResults ?? 0))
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
        guard iso.first == "P" else { return nil }
        let units: [Character: Double] = ["W": 604_800, "D": 86_400, "H": 3600, "M": 60, "S": 1]
        var total = 0.0, digits = ""
        for c in iso.dropFirst() where c != "T" {
            if c.isNumber { digits.append(c); continue }
            guard let unit = units[c], let n = Double(digits) else { return nil }
            total += n * unit
            digits = ""
        }
        return digits.isEmpty ? total : nil
    }

    /// The search endpoint returns titles with HTML entities.
    static func plain(_ s: String) -> String {
        [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")].reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
