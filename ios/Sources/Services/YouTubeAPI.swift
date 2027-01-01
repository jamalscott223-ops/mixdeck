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

/// What YouTube shows anyone: its results page for searches, and its oEmbed endpoint for titles.
struct YouTubeAPI {
    var send: HTTPSend = Net.live
    /// Set in the app, where searches are remembered and counted. Tests leave it out.
    var memory: SearchMemory?

    /// The results page anyone sees without signing in. It isn't an official interface, so YouTube can change it at any time.
    func search(_ text: String, limit: Int = 25) async throws -> [VideoCandidate] {
        let words = "\(limit) \(text.lowercased())"
        if let old = await memory?.videos(for: words) { return old }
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

    /// A single video's title. Throws when it can't be played here.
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
        // Trouble at YouTube's end says nothing about the video.
        if http.statusCode >= 500 { throw AppError.message("YouTube isn’t answering right now. Try again in a minute.") }
        guard http.statusCode == 200, let r = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        return VideoCandidate(id: id, title: r.title, channel: r.author_name)
    }

    /// A public playlist's name. Nil when YouTube won't say.
    func playlistName(_ id: String) async -> String? {
        struct Reply: Decodable { let title: String }
        let url = Net.url("https://www.youtube.com/oembed", ["format": "json", "url": "https://www.youtube.com/playlist?list=\(id)"])
        guard let (data, http) = try? await send(URLRequest(url: url)), http.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.title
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

    /// Turns HTML entities back into characters.
    static func plain(_ s: String) -> String {
        [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")].reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
