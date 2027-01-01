import Foundation

/// Lyrics from LRCLIB, a community database.
struct LyricsService {
    var send: HTTPSend = Net.live
    private struct Reply: Decodable { let duration: Double?; let instrumental: Bool?; let plainLyrics: String?; let syncedLyrics: String? }

    /// Other services write "A, B" and "(feat. C)", which the database often doesn't, so a miss is asked again in short.
    func lyrics(for song: Song) async throws -> Lyrics? {
        if let found = try await lyrics(title: song.title, artist: song.artist, for: song) { return found }
        let title = Matcher.withoutGuests(song.title).trimmingCharacters(in: .whitespaces), artist = MusicBrainz.mainArtist(song.artist)
        guard !title.isEmpty, title != song.title || artist != song.artist else { return nil }
        return try await lyrics(title: title, artist: artist, for: song)
    }

    private func lyrics(title: String, artist: String, for song: Song) async throws -> Lyrics? {
        let q = ["artist_name": artist, "track_name": title]
        let (data, http) = try await Net.patient(Net.named(Net.url("https://lrclib.net/api/search", q)), with: send)
        guard http.statusCode == 200, let all = try? JSONDecoder().decode([Reply].self, from: data) else {
            throw AppError.message("The lyrics service isn’t answering. Try again later.")
        }
        // The closest length is most likely the same recording. Synced lines win when lengths are similar.
        func rank(_ r: Reply) -> Double {
            let off = song.duration.flatMap { d in r.duration.map { abs($0 - d) } } ?? 30
            return off + (r.syncedLyrics == nil ? 20 : 0)
        }
        guard let best = all.min(by: { rank($0) < rank($1) }) else { return nil }
        if let s = best.syncedLyrics.map(Lyrics.parse), !s.isEmpty { return .synced(s) }
        if let p = best.plainLyrics, !p.isEmpty { return .plain(p) }
        return best.instrumental == true ? .instrumental : nil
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
