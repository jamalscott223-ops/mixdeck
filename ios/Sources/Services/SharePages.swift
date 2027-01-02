import Foundation

/// A playlist, album or song on another service, read from the public page its share link opens.
/// Nobody signs in and nothing private can be read. The pages aren't official interfaces, so a service can change them at any time.
enum SharedPage: Equatable {
    enum Kind: String { case playlist, album, track, artist }
    case spotify(Kind, String)
    case deezer(Kind, String)
    case tidal(Kind, String)
    case appleMusic(URL)
    case soundCloud(URL)
    case musi(String)

    var service: String {
        switch self {
        case .spotify: "Spotify"
        case .deezer: "Deezer"
        case .tidal: "TIDAL"
        case .appleMusic: "Apple Music"
        case .soundCloud: "SoundCloud"
        case .musi: "Musi"
        }
    }
}

struct SharePages {
    var send: HTTPSend = Net.live

    /// How many songs a service's quick page lists. The rest come from its full page, so this only shows when that can't be read.
    static let visitorLimit = ["Spotify": 100, "Apple Music": 300]

    func playlist(_ page: SharedPage, progress: ImportProgress = { _, _ in }) async throws -> ImportedPlaylist {
        let found: ImportedPlaylist
        switch page {
        case .spotify(let kind, let id): found = try await spotify(kind, id)
        case .deezer(let kind, let id): found = try await deezer(kind, id, progress)
        case .tidal(let kind, let id): found = try await tidal(kind, id)
        case .appleMusic(let url): found = try await appleMusic(url)
        case .soundCloud(let url): found = try await soundCloud(url, progress)
        case .musi(let code): found = try await musi(code)
        }
        guard !found.tracks.isEmpty else { throw AppError.emptyPlaylist }
        return found
    }

    // MARK: Services

    private func spotify(_ kind: SharedPage.Kind, _ id: String) async throws -> ImportedPlaylist {
        let page = try await load("https://open.spotify.com/embed/\(kind.rawValue)/\(id)", from: "Spotify")
        guard let json = PageData.json(in: page, after: #"<script id="__NEXT_DATA__" type="application/json">"#, before: "</script>") else { throw Self.changed("Spotify") }
        let props = PageData.at(json, "props", "pageProps")
        guard let entity = PageData.at(props, "state", "data", "entity") as? [String: Any] else {
            throw PageData.at(props, "status") == nil ? Self.changed("Spotify") : AppError.notFound("Spotify")
        }
        let name = entity["name"] as? String ?? "Spotify"
        if kind == .track {
            let artists = (entity["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            return ImportedPlaylist(name: name, source: "Spotify", tracks: [ImportedTrack(title: name, artist: artists.joined(separator: ", "), duration: Self.milliseconds(entity["duration"]))])
        }
        let list = entity["trackList"] as? [[String: Any]] ?? []
        let tracks = list.compactMap { item -> ImportedTrack? in
            guard item["entityType"] as? String ?? "track" == "track", let title = item["title"] as? String, !title.isEmpty else { return nil }
            let artist = (item["subtitle"] as? String ?? "").replacingOccurrences(of: "\u{a0}", with: " ")
            return ImportedTrack(title: title, artist: artist, duration: Self.milliseconds(item["duration"]))
        }
        return ImportedPlaylist(name: name, source: "Spotify", tracks: tracks, unavailable: list.count - tracks.count)
    }

    private func appleMusic(_ url: URL) async throws -> ImportedPlaylist {
        let page = try await load(url.absoluteString, from: "Apple Music")
        guard let json = PageData.json(in: page, after: #"id="serialized-server-data">"#, before: "</script>"),
              let first = (PageData.at(json, "data") as? [Any])?.first,
              let sections = PageData.at(first, "data", "sections") as? [[String: Any]] else { throw Self.changed("Apple Music") }
        func items(_ kind: String) -> [[String: Any]] {
            sections.filter { $0["itemKind"] as? String == kind }.flatMap { $0["items"] as? [[String: Any]] ?? [] }
        }
        var songs = items("trackLockup")
        var name = items("containerDetailHeaderLockup").first?["title"] as? String ?? "Apple Music"
        // A link to one song opens its album with the song marked by "?i=".
        if let song = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "i" })?.value,
           let match = songs.first(where: { PageData.at($0, "contentDescriptor", "identifiers", "storeAdamID") as? String == song }) {
            songs = [match]
            name = match["title"] as? String ?? name
        }
        let tracks = songs.compactMap { item -> ImportedTrack? in
            guard let title = item["title"] as? String else { return nil }
            let art = (PageData.at(item, "artwork", "dictionary", "url") as? String)?
                .replacingOccurrences(of: "{w}", with: "300").replacingOccurrences(of: "{h}", with: "300").replacingOccurrences(of: "{f}", with: "jpg")
            return ImportedTrack(title: title, artist: item["artistName"] as? String ?? "", duration: Self.milliseconds(item["duration"]), art: art.flatMap { URL(string: $0) })
        }
        return ImportedPlaylist(name: name, source: "Apple Music", tracks: tracks, unavailable: songs.count - tracks.count)
    }

    private func deezer(_ kind: SharedPage.Kind, _ id: String, _ progress: ImportProgress) async throws -> ImportedPlaylist {
        let root = "https://api.deezer.com/\(kind.rawValue)/\(id)"
        guard let info = try await json(root, from: "Deezer") as? [String: Any], info["error"] == nil else { throw AppError.notFound("Deezer") }
        let name = (info["title"] ?? info["name"]) as? String ?? "Deezer"
        func track(_ item: [String: Any]) -> ImportedTrack? {
            guard let title = item["title"] as? String else { return nil }
            // An album's own songs don't repeat its cover.
            let art = ((PageData.at(item, "album", "cover_medium") ?? info["cover_medium"]) as? String).flatMap { URL(string: $0) }
            return ImportedTrack(title: title, artist: PageData.at(item, "artist", "name") as? String ?? "", duration: (item["duration"] as? NSNumber)?.doubleValue, art: art)
        }
        if kind == .track { return ImportedPlaylist(name: name, source: "Deezer", tracks: [track(info)].compactMap { $0 }) }
        let total = (info["nb_tracks"] as? NSNumber)?.intValue ?? 0
        var tracks: [ImportedTrack] = []
        var read = 0
        while read < 5000 {
            guard let page = try await json("\(root)/\(kind == .artist ? "top" : "tracks")?limit=100&index=\(read)", from: "Deezer") as? [String: Any],
                  let items = page["data"] as? [[String: Any]], !items.isEmpty else { break }
            tracks += items.compactMap(track)
            read += items.count
            await progress(read, max(read, total))
            if read >= total { break }
        }
        return ImportedPlaylist(name: name, source: "Deezer", tracks: tracks, unavailable: max(0, total - tracks.count))
    }

    private func tidal(_ kind: SharedPage.Kind, _ id: String) async throws -> ImportedPlaylist {
        let page = String(decoding: try await load("https://embed.tidal.com/\(kind.rawValue)s/\(id)", from: "TIDAL"), as: UTF8.self)
        func artists(_ html: String?) -> String {
            (html ?? "").components(separatedBy: "</a>").map(PageData.text).filter { !$0.isEmpty }.joined(separator: ", ")
        }
        guard let heading = PageData.between(page, "<h1", "</h1>").map({ PageData.text("<h1" + $0) }) else { throw Self.changed("TIDAL") }
        if kind == .track {
            let artist = artists(PageData.between(page, #"<span class="media-artist""#, "</span>").map { "<span" + $0 })
            return ImportedPlaylist(name: heading, source: "TIDAL", tracks: [ImportedTrack(title: heading, artist: artist, duration: nil)])
        }
        let rows = page.components(separatedBy: "<list-item ").dropFirst()
        let tracks = rows.compactMap { row -> ImportedTrack? in
            guard let title = PageData.between(row, #"slot="title">"#, "</span>").map(PageData.text), !title.isEmpty else { return nil }
            let length = PageData.between(row, #"slot="duration">"#, "<").flatMap(ResultsPage.seconds)
            return ImportedTrack(title: title, artist: artists(PageData.between(row, #"slot="artist">"#, "</span>")), duration: length)
        }
        return ImportedPlaylist(name: heading, source: "TIDAL", tracks: tracks, unavailable: rows.count - tracks.count)
    }

    /// The page describes the first few songs and gives only numbers for the rest, whose names come from SoundCloud's public oEmbed address.
    private func soundCloud(_ url: URL, _ progress: ImportProgress) async throws -> ImportedPlaylist {
        let page = try await load(url.absoluteString, from: "SoundCloud")
        guard let parts = PageData.json(in: page, after: "window.__sc_hydration = ", before: ";</script>") as? [[String: Any]] else { throw Self.changed("SoundCloud") }
        func part(_ kind: String) -> [String: Any]? { parts.first { $0["hydratable"] as? String == kind }?["data"] as? [String: Any] }
        func track(_ item: [String: Any]) -> ImportedTrack? {
            guard let title = item["title"] as? String else { return nil }
            let whole = Self.milliseconds(item["full_duration"]) ?? Self.milliseconds(item["duration"])
            var track = Self.uploaded(title, by: PageData.at(item, "user", "username") as? String ?? "", duration: whole, art: item["artwork_url"] as? String)
            if Self.playsWhole(item), let id = (item["id"] as? NSNumber)?.int64Value { track.soundCloud = SoundCloud.id(id) }
            return track
        }
        if let sound = part("sound") {
            return ImportedPlaylist(name: sound["title"] as? String ?? "SoundCloud", source: "SoundCloud", tracks: [track(sound)].compactMap { $0 })
        }
        guard let list = part("playlist") else { throw AppError.notFound("SoundCloud") }
        let items = list["tracks"] as? [[String: Any]] ?? []
        var found = items.map(track)
        let unnamed = found.indices.filter { found[$0] == nil }
        for start in stride(from: 0, to: unnamed.count, by: 6) {
            try Task.checkCancellation()
            await progress(items.count - unnamed.count + start, items.count)
            try await withThrowingTaskGroup(of: (Int, ImportedTrack?).self) { group in
                for i in unnamed[start..<min(start + 6, unnamed.count)] {
                    guard let id = (items[i]["id"] as? NSNumber)?.int64Value else { continue }
                    group.addTask { (i, try await self.soundCloudTrack(id)) }
                }
                for try await (i, track) in group { found[i] = track }
            }
        }
        let tracks = found.compactMap { $0 }
        return ImportedPlaylist(name: list["title"] as? String ?? "SoundCloud", source: "SoundCloud", tracks: tracks, unavailable: items.count - tracks.count)
    }

    /// Without an account SoundCloud plays only half a minute of some songs. Others are blocked in this country or kept off other apps.
    private static func playsWhole(_ sound: [String: Any]) -> Bool {
        if ["SNIP", "BLOCK"].contains(sound["policy"] as? String ?? "") { return false }
        return (sound["embeddable_by"] as? String ?? "all") == "all"
    }

    /// One song from its own page. Nil when it can't be played whole here.
    func soundCloudSong(_ url: URL) async throws -> ImportedTrack? {
        let list = try await soundCloud(url, { _, _ in })
        guard let track = list.tracks.first, track.soundCloud != nil else { return nil }
        return track
    }

    private func soundCloudTrack(_ id: Int64) async throws -> ImportedTrack? {
        struct Reply: Decodable { let title: String; let author_name: String; let thumbnail_url: String? }
        let url = Net.url("https://soundcloud.com/oembed", ["format": "json", "url": "https://api.soundcloud.com/tracks/\(id)"])
        let (data, http) = try await Net.patient(Net.page(url), with: send)
        guard http.statusCode == 200, let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        let ending = " by \(reply.author_name)"
        var track = Self.uploaded(reply.title.hasSuffix(ending) ? String(reply.title.dropLast(ending.count)) : reply.title, by: reply.author_name, duration: nil, art: reply.thumbnail_url)
        track.soundCloud = SoundCloud.id(id)
        return track
    }

    /// Musi's songs are YouTube videos already, so they need no matching.
    private func musi(_ code: String) async throws -> ImportedPlaylist {
        struct Playlist: Decodable {
            struct Video: Decodable { let video_id: String?; let video_name: String?; let video_creator: String?; let video_duration: Double? }
            let data: [Video]
        }
        let reply = try await json("https://feelthemusi.com/api/v4/playlists/fetch/\(code)", from: "Musi")
        if PageData.at(reply, "error") != nil { throw AppError.notFound("Musi") }
        // The list itself is JSON written inside a JSON string.
        guard let list = PageData.at(reply, "success", "data") as? String, let playlist = try? JSONDecoder().decode(Playlist.self, from: Data(list.utf8)) else { throw Self.changed("Musi") }
        let tracks = playlist.data.compactMap { v -> ImportedTrack? in
            guard let id = v.video_id, let title = v.video_name, ImportLink.parse("https://youtu.be/\(id)") == .youtubeVideo(id) else { return nil }
            return ImportedTrack(title: title, artist: YouTubeAPI.cleanChannel(v.video_creator ?? ""), duration: v.video_duration.flatMap { $0 > 0 ? $0 : nil }, videoID: id)
        }
        let name = (PageData.at(reply, "success", "title") as? String ?? "").trimmingCharacters(in: .whitespaces)
        return ImportedPlaylist(name: name.isEmpty ? "Musi playlist" : name, source: "Musi", tracks: tracks, unavailable: playlist.data.count - tracks.count)
    }

    /// A public or unlisted YouTube playlist of any length, a hundred videos at a time like the site itself.
    /// Nil when the page can't be read this way.
    func youTubePlaylist(_ id: String, progress: ImportProgress) async throws -> ImportedPlaylist? {
        let page = try await load(Net.url("https://www.youtube.com/playlist", ["list": id]).absoluteString, from: "YouTube")
        guard var part = ResultsPage.json(page) else { return nil }
        let html = String(decoding: page, as: UTF8.self)
        let version = PageData.between(html, #""INNERTUBE_CLIENT_VERSION":""#, "\"") ?? ""
        let total = html.range(of: #""content":"[\d,]+ videos""#, options: .regularExpression).flatMap { Int(html[$0].filter(\.isNumber)) } ?? 0
        var tracks: [ImportedTrack] = []
        while tracks.count < 10_000 {
            let before = tracks.count
            ResultsPage.collect("lockupViewModel", in: part) { if let t = Self.video($0) { tracks.append(t) } }
            guard tracks.count > before else { break }
            await progress(tracks.count, max(tracks.count, total))
            var next: String?
            ResultsPage.collect("continuationCommand", in: part) { command in
                guard next == nil else { return }
                next = command["token"] as? String
                if next == nil { ResultsPage.collect("continuationCommand", in: Array(command.values)) { next = next ?? $0["token"] as? String } }
            }
            guard let next, !version.isEmpty, let url = URL(string: "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false") else { break }
            var request = Net.page(url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["context": ["client": ["clientName": "WEB", "clientVersion": version, "hl": "en"]], "continuation": next])
            let (data, http) = try await Net.patient(request, with: send)
            // Better to say so than to import half a playlist without a word.
            guard http.statusCode == 200, let more = try? JSONSerialization.jsonObject(with: data) else {
                throw AppError.message("YouTube stopped after \(tracks.count) songs. Wait a few minutes and try again.")
            }
            part = more
        }
        guard !tracks.isEmpty else { return nil }
        let title = PageData.between(html, "<title>", "</title>").map(PageData.text) ?? ""
        let name = title.hasSuffix(" - YouTube") ? String(title.dropLast(10)) : title
        return ImportedPlaylist(name: name.isEmpty ? "YouTube playlist" : name, source: "YouTube", tracks: tracks, unavailable: max(0, total - tracks.count))
    }

    private static func video(_ item: [String: Any]) -> ImportedTrack? {
        let about = PageData.at(item, "metadata", "lockupMetadataViewModel")
        guard item["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO", let id = item["contentId"] as? String, ImportLink.parse("https://youtu.be/\(id)") == .youtubeVideo(id),
              let title = PageData.at(about, "title", "content") as? String else { return nil }
        let rows = PageData.at(about, "metadata", "contentMetadataViewModel", "metadataRows") as? [[String: Any]] ?? []
        let owner = (rows.first?["metadataParts"] as? [Any])?.first.flatMap { PageData.at($0, "text", "content") as? String } ?? ""
        var length: Double?
        if let image = item["contentImage"] {
            ResultsPage.collect("thumbnailBadgeViewModel", in: image) { if length == nil { length = ($0["text"] as? String).flatMap(ResultsPage.seconds) } }
        }
        return ImportedTrack(title: title, artist: YouTubeAPI.cleanChannel(owner), duration: length, videoID: id)
    }

    // MARK: Helpers

    /// Uploads are often named "Artist - Song", with a label or fan as the uploader.
    private static func uploaded(_ title: String, by user: String, duration: Double?, art: String?) -> ImportedTrack {
        let tidy = YouTubeAPI.tidy(title: title, channel: user)
        let cover = art?.replacingOccurrences(of: "-large.", with: "-t300x300.")
        return ImportedTrack(title: tidy.title, artist: tidy.artist, duration: duration, art: cover.flatMap { URL(string: $0) })
    }
    private static func milliseconds(_ value: Any?) -> Double? { (value as? NSNumber).map { $0.doubleValue / 1000 } }
    private static func changed(_ service: String) -> AppError {
        .message("\(service)’s page couldn’t be read. It may have changed. You can paste the songs as a list instead.")
    }

    private func load(_ address: String, from service: String) async throws -> Data {
        guard let url = URL(string: address) else { throw AppError.invalidLink }
        let (data, http) = try await Net.patient(Net.page(url), with: send)
        switch http.statusCode {
        case 200: return data
        case 401, 403: throw AppError.privatePlaylist(service)
        case 404, 410: throw AppError.notFound(service)
        case 429: throw AppError.message("\(service) is busy. Try again in a few minutes.")
        default: throw AppError.message("\(service): Error \(http.statusCode)")
        }
    }
    private func json(_ address: String, from service: String) async throws -> Any {
        guard let json = try? JSONSerialization.jsonObject(with: try await load(address, from: service)) else { throw Self.changed(service) }
        return json
    }
}

/// Picks data out of web pages.
enum PageData {
    static func json(in page: Data, after start: String, before end: String) -> Any? {
        guard let from = page.range(of: Data(start.utf8)), let to = page.range(of: Data(end.utf8), in: from.upperBound..<page.endIndex) else { return nil }
        return try? JSONSerialization.jsonObject(with: page.subdata(in: from.upperBound..<to.lowerBound))
    }

    static func at(_ node: Any?, _ keys: String...) -> Any? {
        keys.reduce(node) { ($0 as? [String: Any])?[$1] }
    }

    static func between(_ s: String, _ start: String, _ end: String) -> String? {
        guard let from = s.range(of: start), let to = s.range(of: end, range: from.upperBound..<s.endIndex) else { return nil }
        return String(s[from.upperBound..<to.lowerBound])
    }

    /// The words in a piece of HTML.
    static func text(_ html: String) -> String {
        YouTubeAPI.plain(html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Finding albums and playlists

/// An album or playlist found by a search. Opening it starts an import from its link.
struct FoundList: Identifiable, Hashable {
    var id: String { link }
    let title: String
    let detail: String
    let artwork: URL?
    let link: String
}

struct Catalog {
    var send: HTTPSend = Net.live

    /// Apple's public iTunes Search API, which needs no key.
    func albums(_ words: String) async throws -> [FoundList] {
        struct Reply: Decodable {
            struct Album: Decodable { let collectionName: String?; let artistName: String?; let collectionViewUrl: String?; let artworkUrl100: String?; let trackCount: Int? }
            let results: [Album]
        }
        let country = Locale.current.region?.identifier ?? "US"
        let data = try await load("https://itunes.apple.com/search", ["term": words, "entity": "album", "limit": "30", "country": country], "Apple Music")
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw AppError.message("Albums couldn’t be read. Try again.") }
        return Self.unique(reply.results.compactMap { a in
            guard let title = a.collectionName, let link = a.collectionViewUrl else { return nil }
            let art = a.artworkUrl100?.replacingOccurrences(of: "100x100bb", with: "300x300bb")
            return FoundList(title: title, detail: Self.detail(a.artistName, a.trackCount.map(countOfSongs)), artwork: art.flatMap { URL(string: $0) }, link: link)
        })
    }

    func youTubePlaylists(_ words: String) async throws -> [FoundList] {
        let data = try await load("https://www.youtube.com/results", ["search_query": words, "sp": "EgIQAw=="], "YouTube")   // playlists only
        guard let found = ResultsPage.playlists(in: data) else { throw AppError.message("YouTube’s results couldn’t be read. Try again.") }
        return Self.unique(found)
    }

    func soundCloudPlaylists(_ words: String) async throws -> [FoundList] {
        let page = String(decoding: try await load("https://soundcloud.com/search/sets", ["q": words], "SoundCloud"), as: UTF8.self)
        return Self.unique(Self.soundCloudLinks(in: page).compactMap { found in
            guard !found.title.isEmpty, found.path.contains("/sets/") else { return nil }
            let user = found.path.split(separator: "/").first.map(String.init) ?? ""
            return FoundList(title: found.title, detail: user, artwork: nil, link: "https://soundcloud.com" + found.path)
        })
    }

    /// The addresses of the songs SoundCloud finds, best first. Their pages say the rest.
    func soundCloudSongs(_ words: String) async throws -> [URL] {
        let page = String(decoding: try await load("https://soundcloud.com/search/sounds", ["q": words], "SoundCloud"), as: UTF8.self)
        // The links to its own searches are there even when nothing was found.
        guard page.contains(#"<a href="/search/sounds">"#) else { throw AppError.message("SoundCloud’s results couldn’t be read. Try again.") }
        var seen = Set<URL>()
        return Self.soundCloudLinks(in: page).compactMap { found in
            guard !found.path.contains("/sets/"), case .page(.soundCloud(let url))? = ImportLink.parse("https://soundcloud.com" + found.path),
                  seen.insert(url).inserted else { return nil }
            return url
        }
    }

    /// Reads songs from their pages, all at once but kept in order. Leaves out those that don't play whole here.
    /// Throws only when none of the pages could be read.
    func soundCloudSongs(at links: [URL]) async throws -> [ImportedTrack] {
        let pages = SharePages(send: send)
        var found: [Int: ImportedTrack] = [:]
        var read = 0
        var trouble: Error?
        await withTaskGroup(of: (Int, Result<ImportedTrack?, Error>).self) { group in
            for (i, link) in links.enumerated() {
                group.addTask {
                    do {
                        let track = try await pages.soundCloudSong(link)
                        return (i, .success(track))
                    } catch { return (i, .failure(error)) }
                }
            }
            for await (i, result) in group {
                switch result {
                case .success(let track):
                    read += 1
                    if let track { found[i] = track }
                case .failure(let error): trouble = error
                }
            }
        }
        try Task.checkCancellation()
        if read == 0, let trouble { throw trouble }
        return found.sorted { $0.key < $1.key }.map(\.value)
    }

    /// SoundCloud writes its results as plain links for browsers without scripts.
    private static func soundCloudLinks(in page: String) -> [(path: String, title: String)] {
        page.components(separatedBy: #"<li><h2><a href=""#).dropFirst().compactMap { row -> (path: String, title: String)? in
            guard let quote = row.firstIndex(of: "\""), row.hasPrefix("/") else { return nil }
            return (path: String(row[..<quote]), title: PageData.between(row, ">", "</a>").map(PageData.text) ?? "")
        }
    }

    /// Deezer's public search, which has photos of artists. Opening one lists the artist's top songs.
    func artists(_ words: String) async throws -> [FoundList] {
        struct Reply: Decodable { struct Artist: Decodable { let id: Int; let name: String; let picture_medium: String?; let nb_fan: Int? }; let data: [Artist] }
        let data = try await load("https://api.deezer.com/search/artist", ["q": words, "limit": "15"], "Deezer")
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw AppError.message("Artists couldn’t be read. Try again.") }
        return reply.data.filter { ($0.nb_fan ?? 0) > 100 }.map { a in
            FoundList(title: a.name, detail: "Artist", artwork: a.picture_medium.flatMap { URL(string: $0) }, link: "https://www.deezer.com/artist/\(a.id)")
        }
    }

    // MARK: Charts

    struct Charts { var songs: [ImportedTrack] = []; var albums: [FoundList] = []; var playlists: [FoundList] = [] }

    /// Apple's public feeds of what is played most in the user's country.
    func charts() async -> Charts {
        async let songs = chart("songs")
        async let albums = chart("albums")
        async let playlists = chart("playlists")
        func lists(_ items: [ChartItem], _ detail: String) -> [FoundList] {
            items.map { FoundList(title: $0.name, detail: $0.artistName ?? detail, artwork: $0.art, link: $0.url) }
        }
        let tracks = await songs.map { ImportedTrack(title: $0.name, artist: $0.artistName ?? "", art: $0.art) }
        return await Charts(songs: tracks, albums: lists(albums, "Album"), playlists: lists(playlists, "Apple Music"))
    }

    private struct ChartItem: Decodable {
        let name: String; let artistName: String?; let artworkUrl100: String?; let url: String
        var art: URL? { artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "/100x100", with: "/300x300")) } }
    }

    private func chart(_ kind: String) async -> [ChartItem] {
        struct Reply: Decodable { struct Feed: Decodable { let results: [ChartItem] }; let feed: Feed }
        for country in [Locale.current.region?.identifier.lowercased() ?? "us", "us"] {
            if let data = try? await load("https://rss.marketingtools.apple.com/api/v2/\(country)/music/most-played/25/\(kind).json", [:], "Apple Music"),
               let reply = try? JSONDecoder().decode(Reply.self, from: data), !reply.feed.results.isEmpty { return reply.feed.results }
        }
        return []
    }

    /// What people search for that starts with these words. Any trouble just means no suggestions.
    func suggestions(_ words: String) async -> [String] {
        guard let data = try? await load("https://suggestqueries.google.com/complete/search", ["client": "firefox", "ds": "yt", "oe": "utf-8", "q": words], "YouTube"),
              let reply = try? JSONSerialization.jsonObject(with: data) as? [Any], reply.count > 1, let found = reply[1] as? [String] else { return [] }
        return Array(found.prefix(8))
    }

    private func load(_ address: String, _ query: [String: String], _ service: String) async throws -> Data {
        let (data, http) = try await Net.patient(Net.page(Net.url(address, query)), with: send)
        let isLimited = http.statusCode == 429 || http.statusCode == 403 || Net.isOverQuota(data)
        if http.statusCode == 200, !isLimited { return data }
        throw AppError.message(isLimited ? "\(service) is limiting searches. Try again in a few minutes." : "\(service): Error \(http.statusCode)")
    }

    static func detail(_ parts: String?...) -> String { parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
    private static func unique(_ lists: [FoundList]) -> [FoundList] {
        var seen = Set<String>()
        return lists.filter { seen.insert($0.link).inserted }
    }
}
