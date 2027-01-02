import Foundation

/// Lyrics from LRCLIB, a community database.
struct LyricsService {
    var send: HTTPSend = Net.live
    private struct Reply: Decodable {
        let trackName: String?; let artistName: String?
        let duration: Double?; let instrumental: Bool?; let plainLyrics: String?; let syncedLyrics: String?
    }
    /// A title and artist to look for.
    struct Ask: Equatable { let title: String; let artist: String }

    /// Titles are often written differently in the database, so a miss is asked again in another way, at most four times in all.
    /// It stops at the first answer with words.
    func lyrics(for song: Song) async throws -> Lyrics? {
        for ask in Self.asks(for: song) {
            let all = try await search(["artist_name": ask.artist, "track_name": ask.title])
            if let found = Self.best(all, length: song.duration) { return found }
        }
        // The free search also answers with songs that are merely similar, so those have to be the same song by name.
        let last = Self.lastAsk(for: song)
        guard !last.query.isEmpty else { return nil }
        let same = try await search(["q": last.query]).filter { reply in
            last.accepts.contains { Self.isSame($0, title: reply.trackName ?? "", artist: reply.artistName ?? "") }
        }
        return Self.best(same, length: song.duration)
    }

    private func search(_ query: [String: String]) async throws -> [Reply] {
        let (data, http) = try await Net.patient(Net.named(Net.url("https://lrclib.net/api/search", query)), with: send)
        guard http.statusCode == 200, let all = try? JSONDecoder().decode([Reply].self, from: data) else {
            throw AppError.message("The lyrics service isn’t answering. Try again later.")
        }
        return all
    }

    // MARK: What to ask

    /// The title without what video uploads add to it, such as "(Official Video)", "| visualizer" or "prod. by".
    static func cleaned(_ title: String) -> String {
        let extras = [
            #"\s*[\(\[][^\)\]]*\b(official|lyrics?|audio|video|visuali[sz]er|hd|hq|4k|mv|m/v|prod|produced|explicit|remaster(ed)?)\b[^\)\]]*[\)\]]"#,
            #"\s+\|.*$"#,
            #"\s+(prod\.|prod(uced)?\s+by\b).*$"#,
            #"\s+[-–—]?\s*official\s+((music|lyrics?|hd|4k)\s+)?(video|audio|visuali[sz]er)\b.*$"#,
            #"\s+[-–—]\s+(\d{4}\s+)?remaster(ed)?(\s+\d{4})?(\s+version)?\s*$"#,
            #"\s+[-–—]?\s*(with\s+lyrics|lyrics|lyric\s+video|visuali[sz]er)\s*$"#
        ]
        let short = extras.reduce(title) { $0.replacingOccurrences(of: $1, with: "", options: [.regularExpression, .caseInsensitive]) }
            .trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? title.trimmingCharacters(in: .whitespaces) : short
    }

    /// The two sides of "Artist - Title".
    private static func split(_ title: String) -> (left: String, right: String)? {
        guard let dash = [" - ", " – ", " — "].compactMap({ title.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        let left = title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces), right = title[dash.upperBound...].trimmingCharacters(in: .whitespaces)
        return left.isEmpty || right.isEmpty ? nil : (left: left, right: right)
    }

    /// An artist's name for comparing: "Nino Paid", "NinoPaidVEVO" and "Nino Paid - Topic" are the same.
    private static func key(_ artist: String) -> String {
        let name = Matcher.words(artist).filter { !["topic", "official"].contains($0) }.joined()
        return name.hasSuffix("vevo") ? String(name.dropLast(4)) : name
    }

    /// The song by its title and artist, with the artist taken out of the title when it is the same one. `other` is what the title
    /// says when it seems to name somebody else, as when the "artist" is only the channel that uploaded it.
    private static func read(_ song: Song) -> (main: Ask, other: Ask?) {
        let title = cleaned(song.title), artist = YouTubeAPI.cleanChannel(song.artist).trimmingCharacters(in: .whitespaces)
        guard let parts = split(title) else { return (main: Ask(title: title, artist: artist), other: nil) }
        let names = [key(artist), key(MusicBrainz.mainArtist(artist))]
        if names.contains(key(MusicBrainz.mainArtist(parts.left))) { return (main: Ask(title: parts.right, artist: parts.left), other: nil) }
        if names.contains(key(MusicBrainz.mainArtist(parts.right))) { return (main: Ask(title: parts.left, artist: parts.right), other: nil) }
        return (main: Ask(title: title, artist: artist), other: short(Ask(title: parts.right, artist: parts.left)))
    }

    /// Other services write "A, B" and "(feat. C)", which the database often doesn't.
    private static func short(_ ask: Ask) -> Ask {
        let title = Matcher.withoutGuests(ask.title).trimmingCharacters(in: .whitespaces)
        return Ask(title: title.isEmpty ? ask.title : title, artist: MusicBrainz.mainArtist(ask.artist))
    }

    /// The exact searches, best first.
    static func asks(for song: Song) -> [Ask] {
        let (main, other) = read(song)
        var all: [Ask] = []
        for ask in [main, short(main), other].compactMap({ $0 }) where !ask.title.isEmpty && !ask.artist.isEmpty && !all.contains(ask) { all.append(ask) }
        return all
    }

    /// The free search, and the songs that count as an answer to it.
    private static func lastAsk(for song: Song) -> (query: String, accepts: [Ask]) {
        let (main, other) = read(song)
        let whole = short(main)
        if let other {
            // Some write "Title - Artist".
            return (query: "\(other.artist) \(other.title)", accepts: [whole, other, short(Ask(title: other.artist, artist: other.title))])
        }
        // A title alone could be anybody's song.
        return (query: whole.artist.isEmpty ? "" : "\(whole.artist) \(whole.title)", accepts: [whole])
    }

    /// The words that name a song, without "the" or "official".
    private static func names(_ s: String) -> Set<String> {
        let all = Matcher.words(s), kept = all.filter { !Matcher.noise.contains($0) }
        return Set(kept.isEmpty ? all : kept)
    }

    /// True when the titles have the same words and the artists share one.
    static func isSame(_ ask: Ask, title: String, artist: String) -> Bool {
        let wanted = names(ask.title), by = names(ask.artist)
        guard !wanted.isEmpty, !by.isEmpty, !by.isDisjoint(with: names("\(artist) \(title)")) else { return false }
        let found = names(Matcher.withoutGuests(cleaned(title)))
        return found == wanted || found.subtracting(by) == wanted
    }

    // MARK: Which answer

    /// Synced lines win, even from a recording of another length, since those can be shifted to fit. Among equals the closest length
    /// is most likely the same recording.
    private static func best(_ all: [Reply], length: Double?) -> Lyrics? {
        let sorted = all.enumerated().map { (off: difference($0.element.duration, length), place: $0.offset, reply: $0.element) }
            .sorted { ($0.off, $0.place) < ($1.off, $1.place) }.map { $0.reply }
        for reply in sorted {
            if let lines = reply.syncedLyrics.map(Lyrics.parse), lines.contains(where: { !$0.text.isEmpty }) { return .synced(lines) }
        }
        for reply in sorted {
            if let text = reply.plainLyrics, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .plain(text) }
            if reply.instrumental == true { return .instrumental }
        }
        return nil
    }

    private static func difference(_ a: Double?, _ b: Double?) -> Double {
        guard let a, let b else { return 30 }
        return abs(a - b)
    }

    /// A web search for the words, for songs the database doesn't have.
    static func webSearch(for song: Song) -> URL {
        let ask = read(song).main
        return Net.url("https://www.google.com/search", ["q": "\(ask.artist) \(ask.title) lyrics".trimmingCharacters(in: .whitespaces)])
    }
}

/// Artist IDs and genres from MusicBrainz. It asks for at most one request a second.
actor MusicBrainz {
    static let shared = MusicBrainz()
    private let send: HTTPSend
    private var next = Date.distantPast
    init(send: @escaping HTTPSend = Net.live) { self.send = send }

    struct Artist: Decodable {
        struct Tag: Decodable { let count: Int; let name: String }
        let id: String; let score: Int?; let name: String; let tags: [Tag]?
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        for attempt in 0..<3 {
            let wait = next.timeIntervalSinceNow
            next = max(next, Date()).addingTimeInterval(1.1)
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            let (data, http) = try await send(Net.named(url))
            if http.statusCode == 200, let v = try? JSONDecoder().decode(T.self, from: data) { return v }
            guard http.statusCode == 503, attempt < 2 else { break }
            try await Task.sleep(for: .seconds(2))
        }
        throw AppError.message("MusicBrainz is busy. Try again in a minute.")
    }

    func artist(_ name: String) async throws -> Artist? {
        struct Reply: Decodable { let artists: [Artist] }
        let safe = name.replacingOccurrences(of: "\\", with: " ").replacingOccurrences(of: "\"", with: " ")
        let r: Reply = try await get(Net.url("https://musicbrainz.org/ws/2/artist", ["query": "artist:\"\(safe)\"", "limit": "1", "fmt": "json"]))
        return r.artists.first { ($0.score ?? 0) >= 90 }
    }

    /// The most used tag that says something about energy, else the most used one.
    static func genre(from tags: [Artist.Tag]?) -> String? {
        let sorted = (tags ?? []).filter { $0.count > 0 }.sorted { $0.count > $1.count }
        return (sorted.first { DJPlanner.estimatedEnergy(genre: $0.name) != nil } ?? sorted.first)?.name
    }

    /// The main artist of "A, B & C" or "A feat. B".
    static func mainArtist(_ s: String) -> String {
        var name = s
        for cut in [",", " feat", " ft.", " & ", " x "] {
            if let r = name.range(of: cut, options: .caseInsensitive), r.lowerBound > name.startIndex { name = String(name[..<r.lowerBound]) }
        }
        return name.trimmingCharacters(in: .whitespaces)
    }
}

/// Similar songs from Deezer's public artist radio, which needs no account.
struct SongRadio {
    var send: HTTPSend = Net.live

    func tracks(like song: Song) async throws -> [ImportedTrack] {
        let name = MusicBrainz.mainArtist(song.artist)
        struct Artists: Decodable { struct Artist: Decodable { let id: Int; let name: String }; let data: [Artist] }
        struct Songs: Decodable {
            struct Track: Decodable {
                struct Artist: Decodable { let name: String }
                struct Album: Decodable { let cover_medium: String? }
                let title: String; let duration: Double?; let artist: Artist; let album: Album?
            }
            let data: [Track]
        }
        let artists: Artists = try await get(Net.url("https://api.deezer.com/search/artist", ["q": name, "limit": "5"]))
        guard !name.isEmpty, let artist = artists.data.first(where: { Matcher.words($0.name) == Matcher.words(name) }) ?? artists.data.first else {
            throw AppError.message("Couldn’t find “\(song.artist)” to build a radio from.")
        }
        let songs: Songs = try await get(Net.url("https://api.deezer.com/artist/\(artist.id)/radio", ["limit": "25"]))
        let tracks = songs.data.filter { Matcher.words($0.title) != Matcher.words(song.title) }.map { t in
            ImportedTrack(title: t.title, artist: t.artist.name, duration: t.duration, art: t.album?.cover_medium.flatMap { URL(string: $0) })
        }
        guard !tracks.isEmpty else { throw AppError.message("No similar songs for \(name) yet.") }
        return tracks
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        let (data, http) = try await Net.patient(Net.named(url), with: send)
        guard http.statusCode == 200, let value = try? JSONDecoder().decode(T.self, from: data) else { throw AppError.message("Song radio isn’t answering right now.") }
        return value
    }
}
